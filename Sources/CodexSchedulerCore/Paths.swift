import Foundation

public struct AppPaths: Sendable {
    public let baseDirectory: URL
    public let codexHomeDirectory: URL
    public let launchAgentsDirectory: URL

    public init(
        baseDirectory: URL? = nil,
        codexHomeDirectory: URL? = nil,
        launchAgentsDirectory: URL? = nil
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let envCodexHome = ProcessInfo.processInfo.environment["CODEX_HOME"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }

        self.baseDirectory = baseDirectory ?? home
            .appendingPathComponent("Library/Application Support/CodexScheduler", isDirectory: true)
        self.codexHomeDirectory = codexHomeDirectory ?? envCodexHome ?? home
            .appendingPathComponent(".codex", isDirectory: true)
        self.launchAgentsDirectory = launchAgentsDirectory ?? home
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    }

    public static let `default` = AppPaths()

    public static let bundleIdentifier = "io.codexscheduler.app"
    public static let loginAgentLabel = "io.codexscheduler.login"

    public var tasksFile: URL { baseDirectory.appendingPathComponent("tasks.json") }
    public var historyFile: URL { baseDirectory.appendingPathComponent("run_history.json") }
    public var templatesFile: URL { baseDirectory.appendingPathComponent("templates.json") }
    public var preferencesFile: URL { baseDirectory.appendingPathComponent("preferences.json") }
    public var promptsDirectory: URL { baseDirectory.appendingPathComponent("prompts", isDirectory: true) }
    public var logsDirectory: URL { baseDirectory.appendingPathComponent("logs", isDirectory: true) }

    public var codexStateDB: URL { codexHomeDirectory.appendingPathComponent("state_5.sqlite") }
    public var codexLogsDB: URL { codexHomeDirectory.appendingPathComponent("logs_2.sqlite") }
    public var codexQueueDB: URL { codexHomeDirectory.appendingPathComponent("queue_1.sqlite") }
    public var codexLocksDirectory: URL { codexHomeDirectory.appendingPathComponent("thread-writer-locks", isDirectory: true) }

    public func ensureDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: promptsDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: launchAgentsDirectory, withIntermediateDirectories: true)
    }

    public func plistURL(for label: String) -> URL {
        launchAgentsDirectory.appendingPathComponent("\(label).plist")
    }

    /// 优先返回当前运行中的 .app 包路径，否则回退到 /Applications/CodexScheduler.app 或可执行文件上级
    public static func resolveCurrentAppBundlePath() -> String {
        let bundlePath = Bundle.main.bundleURL.path
        if bundlePath.hasSuffix(".app") {
            return bundlePath
        }
        let standardApp = "/Applications/CodexScheduler.app"
        if FileManager.default.fileExists(atPath: standardApp) {
            return standardApp
        }
        return bundlePath
    }

    /// 自动探测 Codex CLI 二进制（优先 ChatGPT/Codex 桌面端同版本内置 CLI，确保支持 codex queue）
    public static func resolveCodexBinary() -> String? {
        let fm = FileManager.default
        if let override = ProcessInfo.processInfo.environment["CODEX_SCHEDULER_CODEX_BIN"],
           !override.isEmpty,
           fm.isExecutableFile(atPath: override) {
            return override
        }

        let home = fm.homeDirectoryForCurrentUser.path
        var candidates: [String] = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/ChatGPT.app/Contents/Resources/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            "\(home)/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "\(home)/.npm-global/bin/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex"
        ]

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = "\(dir)/codex"
                if !candidates.contains(candidate) {
                    candidates.append(candidate)
                }
            }
        }

        for path in candidates {
            if fm.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    /// 解析伴生无界面执行器路径（优先查找当前进程同级目录的 codex-scheduler-runner）
    public static func resolveRunnerBinary() -> String {
        let fm = FileManager.default
        if let override = ProcessInfo.processInfo.environment["CODEX_SCHEDULER_RUNNER_BIN"],
           !override.isEmpty,
           fm.isExecutableFile(atPath: override) {
            return override
        }
        if let execURL = Bundle.main.executableURL {
            let sibling = execURL.deletingLastPathComponent().appendingPathComponent("codex-scheduler-runner").path
            if fm.isExecutableFile(atPath: sibling) {
                return sibling
            }
        }
        if let arg0 = CommandLine.arguments.first {
            let url = URL(fileURLWithPath: arg0).resolvingSymlinksInPath()
            let sibling = url.deletingLastPathComponent().appendingPathComponent("codex-scheduler-runner").path
            if fm.isExecutableFile(atPath: sibling) {
                return sibling
            }
        }
        let standard = "/Applications/CodexScheduler.app/Contents/MacOS/codex-scheduler-runner"
        if fm.isExecutableFile(atPath: standard) {
            return standard
        }
        return "codex-scheduler-runner"
    }

    public static func buildExecutionEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["HOME"] = home
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["LC_ALL"] = env["LC_ALL"] ?? "en_US.UTF-8"

        let commonPaths = [
            "\(home)/.local/bin",
            "\(home)/.bun/bin",
            "\(home)/.n/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.yarn/bin",
            "\(home)/.cargo/bin",
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
            "/Library/Apple/usr/bin"
        ]
        let current = env["PATH"] ?? ""
        let merged = (current.split(separator: ":").map(String.init) + commonPaths)
            .reduce(into: [String]()) { acc, item in
                if !item.isEmpty && !acc.contains(item) {
                    acc.append(item)
                }
            }
        env["PATH"] = merged.joined(separator: ":")
        return env
    }
}
