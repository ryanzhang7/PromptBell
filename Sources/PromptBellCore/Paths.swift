import Foundation

public struct AppPaths: Sendable {
    public let baseDirectory: URL
    public let legacyCodexSchedulerDirectory: URL
    public let codexHomeDirectory: URL
    public let claudeHomeDirectory: URL
    public let geminiHomeDirectory: URL
    public let launchAgentsDirectory: URL

    public init(
        baseDirectory: URL? = nil,
        legacyCodexSchedulerDirectory: URL? = nil,
        codexHomeDirectory: URL? = nil,
        claudeHomeDirectory: URL? = nil,
        geminiHomeDirectory: URL? = nil,
        launchAgentsDirectory: URL? = nil
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let envCodexHome = ProcessInfo.processInfo.environment["CODEX_HOME"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }

        self.baseDirectory = baseDirectory ?? home
            .appendingPathComponent("Library/Application Support/PromptBell", isDirectory: true)
        self.legacyCodexSchedulerDirectory = legacyCodexSchedulerDirectory ?? home
            .appendingPathComponent("Library/Application Support/CodexScheduler", isDirectory: true)
        self.codexHomeDirectory = codexHomeDirectory ?? envCodexHome ?? home
            .appendingPathComponent(".codex", isDirectory: true)
        self.claudeHomeDirectory = claudeHomeDirectory ?? home
            .appendingPathComponent(".claude", isDirectory: true)
        self.geminiHomeDirectory = geminiHomeDirectory ?? home
            .appendingPathComponent(".gemini", isDirectory: true)
        self.launchAgentsDirectory = launchAgentsDirectory ?? home
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    }

    public static let `default` = AppPaths()

    public static let bundleIdentifier = "io.promptbell.app"
    public static let loginAgentLabel = "io.promptbell.login"
    public static let legacyLoginAgentLabel = "io.codexscheduler.login"

    public var tasksFile: URL { baseDirectory.appendingPathComponent("tasks.json") }
    public var historyFile: URL { baseDirectory.appendingPathComponent("run_history.json") }
    public var templatesFile: URL { baseDirectory.appendingPathComponent("templates.json") }
    public var preferencesFile: URL { baseDirectory.appendingPathComponent("preferences.json") }
    public var promptsDirectory: URL { baseDirectory.appendingPathComponent("prompts", isDirectory: true) }
    public var logsDirectory: URL { baseDirectory.appendingPathComponent("logs", isDirectory: true) }

    public var codexStateDB: URL { codexHomeDirectory.appendingPathComponent("state_5.sqlite") }
    public var codexLogsDB: URL { codexHomeDirectory.appendingPathComponent("logs_2.sqlite") }
    public var codexQueueDB: URL { codexHomeDirectory.appendingPathComponent("queue_1.sqlite") }
    public var codexThreadHistoryDB: URL { codexHomeDirectory.appendingPathComponent("thread_history_1.sqlite") }
    public var codexSessionsDirectory: URL { codexHomeDirectory.appendingPathComponent("sessions", isDirectory: true) }
    public var codexLocksDirectory: URL { codexHomeDirectory.appendingPathComponent("thread-writer-locks", isDirectory: true) }
    public var codexDesktopAppSupportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Codex", isDirectory: true)
    }

    public var claudeProjectsDirectory: URL { claudeHomeDirectory.appendingPathComponent("projects", isDirectory: true) }
    public var geminiTmpDirectory: URL { geminiHomeDirectory.appendingPathComponent("tmp", isDirectory: true) }
    public var antigravityBrainDirectory: URL {
        geminiHomeDirectory.appendingPathComponent("antigravity/brain", isDirectory: true)
    }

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

    public static func resolveCurrentAppBundlePath() -> String {
        let bundlePath = Bundle.main.bundleURL.path
        if bundlePath.hasSuffix(".app") {
            return bundlePath
        }
        let standardApp = "/Applications/PromptBell.app"
        if FileManager.default.fileExists(atPath: standardApp) {
            return standardApp
        }
        return bundlePath
    }

    public static func resolveCodexDesktopAppPath() -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "/Applications/ChatGPT.app",
            "/Applications/Codex.app",
            "\(home)/Applications/Codex.app"
        ]
        return candidates.first { fm.fileExists(atPath: $0) }
    }

    public static func resolveCodexBinary() -> String? {
        let fm = FileManager.default
        for envKey in ["PROMPTBELL_CODEX_BIN", "CODEX_SCHEDULER_CODEX_BIN"] {
            if let override = ProcessInfo.processInfo.environment[envKey],
               !override.isEmpty,
               fm.isExecutableFile(atPath: override) {
                return override
            }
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
        appendFromPATH(binaryName: "codex", to: &candidates)
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    public static func resolveClaudeBinary() -> String? {
        let fm = FileManager.default
        if let override = ProcessInfo.processInfo.environment["PROMPTBELL_CLAUDE_BIN"],
           !override.isEmpty,
           fm.isExecutableFile(atPath: override) {
            return override
        }
        let home = fm.homeDirectoryForCurrentUser.path
        var candidates: [String] = [
            "\(home)/.local/bin/claude",
            "\(home)/.npm-global/bin/claude",
            "\(home)/.bun/bin/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude"
        ]
        appendFromPATH(binaryName: "claude", to: &candidates)
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    public static func resolveGeminiBinary() -> String? {
        let fm = FileManager.default
        if let override = ProcessInfo.processInfo.environment["PROMPTBELL_GEMINI_BIN"],
           !override.isEmpty,
           fm.isExecutableFile(atPath: override) {
            return override
        }
        let home = fm.homeDirectoryForCurrentUser.path
        var candidates: [String] = [
            "/opt/homebrew/bin/gemini",
            "/usr/local/bin/gemini",
            "\(home)/.npm-global/bin/gemini",
            "\(home)/.local/bin/gemini"
        ]
        appendFromPATH(binaryName: "gemini", to: &candidates)
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    public static func resolveRunnerBinary() -> String {
        let fm = FileManager.default
        if let override = ProcessInfo.processInfo.environment["PROMPTBELL_RUNNER_BIN"],
           !override.isEmpty,
           fm.isExecutableFile(atPath: override) {
            return override
        }
        if let execURL = Bundle.main.executableURL {
            let sibling = execURL.deletingLastPathComponent().appendingPathComponent("promptbell-runner").path
            if fm.isExecutableFile(atPath: sibling) {
                return sibling
            }
        }
        if let arg0 = CommandLine.arguments.first {
            let url = URL(fileURLWithPath: arg0).resolvingSymlinksInPath()
            let sibling = url.deletingLastPathComponent().appendingPathComponent("promptbell-runner").path
            if fm.isExecutableFile(atPath: sibling) {
                return sibling
            }
        }
        let standard = "/Applications/PromptBell.app/Contents/MacOS/promptbell-runner"
        if fm.isExecutableFile(atPath: standard) {
            return standard
        }
        return "promptbell-runner"
    }

    private static func appendFromPATH(binaryName: String, to candidates: inout [String]) {
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let c = "\(dir)/\(binaryName)"
                if !candidates.contains(c) {
                    candidates.append(c)
                }
            }
        }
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
