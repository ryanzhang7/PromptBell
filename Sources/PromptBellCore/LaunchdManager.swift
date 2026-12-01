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
        // 通过 Apple 系统签名 /bin/sh exec 拉起伴生执行器，避免 ad-hoc 升级覆盖 .app 后触发 launchd LWCR OS_REASON_CODESIGNING (-9)
        let escapedRunner = Self.shellQuote(runnerPath)
        let execCmd = "exec \(escapedRunner) run \(task.id.uuidString)"

        return [
            "Label": task.launchdLabel,
            "ProgramArguments": ["/bin/sh", "-c", execCmd],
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

    public func buildRetryPlistData(
        task: ScheduledTask,
        retryDate: Date,
        nextAttempt: Int,
        runnerPath: String,
        calendar: Calendar = .current
    ) throws -> Data {
        let comps = calendar.dateComponents([.month, .day, .hour, .minute], from: retryDate)
        var interval: [String: Int] = [:]
        if let m = comps.month { interval["Month"] = m }
        if let d = comps.day { interval["Day"] = d }
        if let h = comps.hour { interval["Hour"] = h }
        if let min = comps.minute { interval["Minute"] = min }

        let outLog = paths.logsDirectory.appendingPathComponent("launchd_retry_\(task.shortId).out.log").path
        let errLog = paths.logsDirectory.appendingPathComponent("launchd_retry_\(task.shortId).err.log").path
        let escapedRunner = Self.shellQuote(runnerPath)
        let execCmd = "exec \(escapedRunner) run \(task.id.uuidString) --retry-attempt \(nextAttempt)"

        let obj: [String: Any] = [
            "Label": task.retryLaunchdLabel,
            "ProgramArguments": ["/bin/sh", "-c", execCmd],
            "StartCalendarInterval": interval,
            "RunAtLoad": false,
            "AbandonProcessGroup": true,
            "StandardOutPath": outLog,
            "StandardErrorPath": errLog
        ]
        return try PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0)
    }

    /// 批量重同步所有活跃定时任务（刷新旧版 plist 与 launchd 注册状态，防止升级覆盖后 cdhash 失效）
    @discardableResult
    public func resyncAllActiveAgents(tasks: [ScheduledTask], runnerPath: String = AppPaths.resolveRunnerBinary()) -> Int {
        var count = 0
        for task in tasks where task.enabled && task.nextFireDate() != nil {
            if (try? syncTaskAgent(task: task, runnerPath: runnerPath)) != nil {
                count += 1
            }
        }
        return count
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public func syncTaskAgent(task: ScheduledTask, runnerPath: String = AppPaths.resolveRunnerBinary()) throws {
        try paths.ensureDirectories()
        let plistURL = paths.plistURL(for: task.launchdLabel)

        _ = ShellRunner.run("/bin/launchctl", arguments: ["bootout", "gui/\(uidString)/\(task.launchdLabel)"])
        // 同时清理旧版 CodexScheduler 同短 ID 的遗留任务，防止重复触发
        removeLegacyTaskAgentIfPresent(shortId: task.shortId)

        guard task.enabled, task.nextFireDate() != nil else {
            try? FileManager.default.removeItem(at: plistURL)
            removeTaskAgent(label: task.retryLaunchdLabel)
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

    public func scheduleRetryAgent(
        task: ScheduledTask,
        at retryDate: Date,
        nextAttempt: Int,
        runnerPath: String = AppPaths.resolveRunnerBinary()
    ) throws {
        try paths.ensureDirectories()
        let label = task.retryLaunchdLabel
        let plistURL = paths.plistURL(for: label)

        let data = try buildRetryPlistData(task: task, retryDate: retryDate, nextAttempt: nextAttempt, runnerPath: runnerPath)
        try data.write(to: plistURL, options: .atomic)

        // 若当前进程本身就是 retry label，需要异步重注册避免立刻杀死自己；否则同步重注册
        let cmd = "sleep 2; /bin/launchctl bootout gui/\(uidString)/\(label) >/dev/null 2>&1 || true; /bin/launchctl bootstrap gui/\(uidString) '\(plistURL.path)' >/dev/null 2>&1 || true"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
        proc.arguments = ["/bin/sh", "-c", cmd]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    public func removeTaskAgent(label: String) {
        _ = ShellRunner.run("/bin/launchctl", arguments: ["bootout", "gui/\(uidString)/\(label)"])
        try? FileManager.default.removeItem(at: paths.plistURL(for: label))
    }

    public func removeLegacyTaskAgentIfPresent(shortId: String) {
        let legacyLabel = "io.codexscheduler.task.\(shortId)"
        let legacyURL = paths.plistURL(for: legacyLabel)
        if FileManager.default.fileExists(atPath: legacyURL.path) {
            removeTaskAgent(label: legacyLabel)
        }
    }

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

    public func hasLegacyLoginAgent() -> Bool {
        FileManager.default.fileExists(atPath: paths.plistURL(for: AppPaths.legacyLoginAgentLabel).path)
    }

    public func removeLegacyLoginAgent() {
        removeTaskAgent(label: AppPaths.legacyLoginAgentLabel)
    }

    public func setLoginAgentEnabled(_ enabled: Bool, appBundlePath: String = AppPaths.resolveCurrentAppBundlePath()) throws {
        try paths.ensureDirectories()
        let label = AppPaths.loginAgentLabel
        let plistURL = paths.plistURL(for: label)

        _ = ShellRunner.run("/bin/launchctl", arguments: ["bootout", "gui/\(uidString)/\(label)"])
        removeLegacyLoginAgent()

        if !enabled {
            try? FileManager.default.removeItem(at: plistURL)
            return
        }

        // 使用系统签名 /usr/bin/open 启动菜单栏常驻 App，免疫版本覆盖升级引起的 cdhash 失配
        let programArgs = ["/usr/bin/open", "-a", appBundlePath, "--args", "--background"]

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
    public func acquire(reason: String = "PromptBell 正在等待定时任务触发") -> Bool {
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

    public func sync(shouldPrevent: Bool, reason: String = "PromptBell 正在等待定时任务触发") {
        if shouldPrevent {
            acquire(reason: reason)
        } else {
            release()
        }
    }
}
