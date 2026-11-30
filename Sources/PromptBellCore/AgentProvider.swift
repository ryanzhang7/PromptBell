import Foundation

public struct DeliveryContext: Sendable {
    public let task: ScheduledTask
    public let target: TaskTarget
    public let prompt: String
    public let promptFileURL: URL
    public let logFileURL: URL
    public let environment: [String: String]

    public init(
        task: ScheduledTask,
        target: TaskTarget,
        prompt: String,
        promptFileURL: URL,
        logFileURL: URL,
        environment: [String: String]
    ) {
        self.task = task
        self.target = target
        self.prompt = prompt
        self.promptFileURL = promptFileURL
        self.logFileURL = logFileURL
        self.environment = environment
    }
}

public struct ProviderDeliveryOutcome: Sendable {
    public let result: TargetRunResult
    public let usedCLIFallback: Bool
    public let needsQueueVerification: Bool

    public init(
        result: TargetRunResult,
        usedCLIFallback: Bool = false,
        needsQueueVerification: Bool = false
    ) {
        self.result = result
        self.usedCLIFallback = usedCLIFallback
        self.needsQueueVerification = needsQueueVerification
    }
}

public protocol AgentProvider: Sendable {
    var id: ProviderID { get }
    var capabilities: ProviderCapabilities { get }
    func binaryPath() -> String?
    func version() -> String?
    func isDesktopRunning() -> Bool
    func listSessions(limit: Int) -> [AgentSession]
    func detectLatestUsageLimit(lookbackHours: TimeInterval) -> UsageLimitInfo?
    func openSessionInDesktop(sessionId: String) -> Bool
    func deliver(_ context: DeliveryContext) -> ProviderDeliveryOutcome
}

public extension AgentProvider {
    func isInstalled() -> Bool {
        binaryPath() != nil
    }

    func openSessionInDesktop(sessionId: String) -> Bool {
        false
    }

    func collectStatus(sessionLimit: Int = 60) -> ProviderStatus {
        let bin = binaryPath()
        let sessions = listSessions(limit: sessionLimit)
        let loaded = sessions.filter(\.isLoadedInDesktop).count
        let limit = capabilities.supportsLimitDetection ? detectLatestUsageLimit(lookbackHours: 24) : nil
        return ProviderStatus(
            provider: id,
            installed: bin != nil || id == .customCommand,
            binaryPath: bin,
            version: bin != nil ? version() : nil,
            desktopRunning: isDesktopRunning(),
            sessionCount: sessions.count,
            loadedCount: loaded,
            usageLimit: limit
        )
    }
}

public final class ProviderRegistry: Sendable {
    public let codex: CodexProvider
    public let claudeCode: ClaudeCodeProvider
    public let geminiCLI: GeminiCLIProvider
    public let customCommand: CustomCommandProvider

    public init(paths: AppPaths = .default) {
        self.codex = CodexProvider(paths: paths)
        self.claudeCode = ClaudeCodeProvider(paths: paths)
        self.geminiCLI = GeminiCLIProvider(paths: paths)
        self.customCommand = CustomCommandProvider()
    }

    public var allProviders: [any AgentProvider] {
        [codex, claudeCode, geminiCLI, customCommand]
    }

    public func provider(for id: ProviderID) -> any AgentProvider {
        switch id {
        case .codex: return codex
        case .claudeCode: return claudeCode
        case .geminiCLI: return geminiCLI
        case .customCommand: return customCommand
        }
    }

    public func allSessions(limitPerProvider: Int = 60) -> [AgentSession] {
        var combined: [AgentSession] = []
        for p in [codex as any AgentProvider, claudeCode, geminiCLI] {
            combined.append(contentsOf: p.listSessions(limit: limitPerProvider))
        }
        return combined.sorted { lhs, rhs in
            if lhs.isLoadedInDesktop != rhs.isLoadedInDesktop {
                return lhs.isLoadedInDesktop
            }
            if lhs.isPinned != rhs.isPinned {
                return lhs.isPinned
            }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    public func allStatuses() -> [ProviderStatus] {
        allProviders.map { $0.collectStatus(sessionLimit: 60) }
    }
}
