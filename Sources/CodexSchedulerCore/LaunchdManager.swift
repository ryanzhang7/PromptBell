import Foundation
import IOKit.pwr_mgt

public final class LaunchdManager: Sendable {
    public let paths: AppPaths

    public init(paths: AppPaths = .default) {
        self.paths = paths
    }

    public var uidString: String {
        String(getuid())
    }

    public func buildTaskPlistObject(
        task: ScheduledTask,
        runnerPath: String,
        calendar: Calendar = .current
    ) -> [String: Any] {
        var interval: [String: Int] = [:]
        switch task.schedule {
        case .once(let date):
            let comps = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
            if let m = comps.month { interval["Month"] = m }
            if let d = comps.day { interval["Day"] = d }
            if let h = comps.hour { interval["Hour"] = h }
            if let min = comps.minute { interval["Minute"] = min }
        case .daily(let hour, let minute):
            interval["Hour"] = hour
            interval["Minute"] = minute
        case .weekly(let weekday, let hour, let minute):
            interval["Weekday"] = ScheduleKind.launchdWeekday(fromCalendarWeekday: weekday)
            interval["Hour"] = hour
            interval["Minute"] = minute
        }

        let outLog = paths.logsDirectory.appendingPathComponent("launchd_\(task.shortId).out.log").path
        let errLog = paths.logsDirectory.appendingPathComponent("launchd_\(task.shortId).err.log").path

        return [
            "Label": task.launchdLabel,
            "ProgramArguments": [runnerPath, "run", task.id.uuidString],
            "StartCalendarInterval": interval,
            "RunAtLoad": false,
            "AbandonProcessGroup": true,
            "StandardOutPath": outLog,
            "StandardErrorPath": errLog
        ]
    }

    public func buildTaskPlistData(
        task: ScheduledTask,
        runnerPath: String,
        calendar: Calendar = .current
    ) throws -> Data {
        let obj = buildTaskPlistObject(task: task, runnerPath: runnerPath, calendar: calendar)
        return try PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0)
    }

    /// 同步单个任务的 LaunchAgent（启用且未来有效 -> 写入并 bootstrap；否则卸载并清理）
    public func syncTaskAgent(task: ScheduledTask, runnerPath: String = AppPaths.resolveRunnerBinary()) throws {
        try paths.ensureDirectories()
        let plistURL = paths.plistURL(for: task.launchdLabel)

        // 先尝试卸载旧定义，忽略不存在的错误
        _ = ShellRunner.run("/bin/launchctl", arguments: ["bootout", "gui/\(uidString)/\(task.launchdLabel)"])

        guard task.enabled, task.nextFireDate() != nil else {
            try? FileManager.default.removeItem(at: plistURL)
            return
        }

        let data = try buildTaskPlistData(task: task, runnerPath: runnerPath)
        try data.write(to: plistURL, options: .atomic)

        let boot = ShellRunner.run("/bin/launchctl", arguments: ["bootstrap", "gui/\(uidString)", plistURL.path])
        if boot.exitCode != 0 {
            throw NSError(
                domain: "LaunchdManager",
                code: Int(boot.exitCode),
                userInfo: [NSLocalizedDescriptionKey: "launchctl bootstrap 失败: \(boot.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"]
            )
        }
    }

    public func removeTaskAgent(label: String) {
        _ = ShellRunner.run("/bin/launchctl", arguments: ["bootout", "gui/\(uidString)/\(label)"])
        let plistURL = paths.plistURL(for: label)
        try? FileManager.default.removeItem(at: plistURL)
    }

    /// 供一次性任务在 runner 自身收尾时调用：先删 plist，再延迟 2 秒异步 bootout 避免提前终止自身或已拉起的应用
    public func cleanupOnceTaskAgentAsync(label: String) {
        let plistURL = paths.plistURL(for: label)
        try? FileManager.default.removeItem(at: plistURL)
        let cmd = "sleep 2; /bin/launchctl bootout gui/\(uidString)/\(label) >/dev/null 2>&1 || true"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
        proc.arguments = ["/bin/sh", "-c", cmd]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }

    // MARK: - Login Item for Menu Bar App

    public func isLoginAgentEnabled() -> Bool {
        FileManager.default.fileExists(atPath: paths.plistURL(for: AppPaths.loginAgentLabel).path)
    }

    public func setLoginAgentEnabled(_ enabled: Bool, appBundlePath: String = AppPaths.resolveCurrentAppBundlePath()) throws {
        try paths.ensureDirectories()
        let label = AppPaths.loginAgentLabel
        let plistURL = paths.plistURL(for: label)

        _ = ShellRunner.run("/bin/launchctl", arguments: ["bootout", "gui/\(uidString)/\(label)"])

        if !enabled {
            try? FileManager.default.removeItem(at: plistURL)
            return
        }

        let execPath = "\(appBundlePath)/Contents/MacOS/CodexScheduler"
        let programArgs: [String]
        if FileManager.default.isExecutableFile(atPath: execPath) {
            programArgs = [execPath, "--background"]
        } else {
            programArgs = ["/usr/bin/open", "-a", appBundlePath, "--args", "--background"]
        }

        let plistObj: [String: Any] = [
            "Label": label,
            "ProgramArguments": programArgs,
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive",
            "StandardOutPath": paths.logsDirectory.appendingPathComponent("app_login.out.log").path,
            "StandardErrorPath": paths.logsDirectory.appendingPathComponent("app_login.err.log").path
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plistObj, format: .xml, options: 0)
        try data.write(to: plistURL, options: .atomic)

        // 只做 enable/bootstrap 时不要立刻重复起第二个实例，直接写 plist 并在系统下次登录时生效；
        // 如果尚未加载可仅写入 plist（launchd 会在登录自动加载 ~/Library/LaunchAgents/*.plist）
    }
}

/// 基于 macOS 原生 IOKit IOPMAssertion 的轻量空闲防休眠管理器（无子进程残留）
public final class SleepPreventor: @unchecked Sendable {
    private let lock = NSLock()
    private var assertionID: IOPMAssertionID = 0
    private var isActive: Bool = false

    public init() {}

    deinit {
        release()
    }

    public var active: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isActive
    }

    @discardableResult
    public func acquire(reason: String = "CodexScheduler 正在等待定时任务触发") -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isActive { return true }
        var id: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &id
        )
        if status == kIOReturnSuccess {
            assertionID = id
            isActive = true
            return true
        }
        return false
    }

    public func release() {
        lock.lock()
        defer { lock.unlock() }
        guard isActive else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        isActive = false
    }

    public func sync(shouldPrevent: Bool, reason: String = "CodexScheduler 正在等待定时任务触发") {
        if shouldPrevent {
            acquire(reason: reason)
        } else {
            release()
        }
    }
}
