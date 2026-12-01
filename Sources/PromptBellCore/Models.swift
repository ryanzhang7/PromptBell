import Foundation

public enum ProviderID: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case codex
    case claudeCode
    case geminiCLI
    case customCommand

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .claudeCode: return "Claude Code"
        case .geminiCLI: return "Gemini CLI"
        case .customCommand: return "Custom CLI"
        }
    }

    public var symbolName: String {
        switch self {
        case .codex: return "sparkles"
        case .claudeCode: return "brain.head.profile"
        case .geminiCLI: return "diamond.fill"
        case .customCommand: return "terminal"
        }
    }
}

public struct ProviderCapabilities: Equatable, Sendable {
    public let supportsLiveDesktopQueue: Bool
    public let supportsSessionResume: Bool
    public let supportsNewTask: Bool
    public let supportsLimitDetection: Bool
    public let supportsDesktopDeepLink: Bool

    public init(
        supportsLiveDesktopQueue: Bool,
        supportsSessionResume: Bool,
        supportsNewTask: Bool,
        supportsLimitDetection: Bool,
        supportsDesktopDeepLink: Bool
    ) {
        self.supportsLiveDesktopQueue = supportsLiveDesktopQueue
        self.supportsSessionResume = supportsSessionResume
        self.supportsNewTask = supportsNewTask
        self.supportsLimitDetection = supportsLimitDetection
        self.supportsDesktopDeepLink = supportsDesktopDeepLink
    }
}

public struct ProviderStatus: Identifiable, Equatable, Sendable {
    public var id: ProviderID { provider }
    public let provider: ProviderID
    public let installed: Bool
    public let binaryPath: String?
    public let version: String?
    public let desktopRunning: Bool
    public let sessionCount: Int
    public let loadedCount: Int
    public let usageLimit: UsageLimitInfo?

    public init(
        provider: ProviderID,
        installed: Bool,
        binaryPath: String?,
        version: String?,
        desktopRunning: Bool,
        sessionCount: Int,
        loadedCount: Int,
        usageLimit: UsageLimitInfo?
    ) {
        self.provider = provider
        self.installed = installed
        self.binaryPath = binaryPath
        self.version = version
        self.desktopRunning = desktopRunning
        self.sessionCount = sessionCount
        self.loadedCount = loadedCount
        self.usageLimit = usageLimit
    }
}

public struct AgentSession: Identifiable, Codable, Hashable, Sendable {
    public let provider: ProviderID
    public let sessionId: String
    public let name: String
    public let cwd: String
    public let model: String
    public let reasoningEffort: String
    public let updatedAt: Date
    public let isPinned: Bool
    public let isLoadedInDesktop: Bool
    public let estimatedTokens: Int?

    public var id: String { "\(provider.rawValue)::\(sessionId)" }

    public init(
        provider: ProviderID,
        sessionId: String,
        name: String,
        cwd: String,
        model: String = "",
        reasoningEffort: String = "",
        updatedAt: Date,
        isPinned: Bool = false,
        isLoadedInDesktop: Bool = false,
        estimatedTokens: Int? = nil
    ) {
        self.provider = provider
        self.sessionId = sessionId
        self.name = name
        self.cwd = cwd
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.updatedAt = updatedAt
        self.isPinned = isPinned
        self.isLoadedInDesktop = isLoadedInDesktop
        self.estimatedTokens = estimatedTokens
    }

    public var shortCwd: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if cwd.hasPrefix(home) {
            return "~" + cwd.dropFirst(home.count)
        }
        return cwd
    }

    public var formattedTokens: String? {
        guard let t = estimatedTokens, t > 0 else { return nil }
        if t >= 1_000_000 {
            return String(format: "%.1fM tok", Double(t) / 1_000_000.0)
        }
        if t >= 1000 {
            return "\(t / 1000)k tok"
        }
        return "\(t) tok"
    }
}

public struct UsageLimitInfo: Codable, Equatable, Sendable {
    public let provider: ProviderID
    public let detectedAt: Date
    public let resetAt: Date
    public let rawMessage: String

    public init(
        provider: ProviderID = .codex,
        detectedAt: Date,
        resetAt: Date,
        rawMessage: String
    ) {
        self.provider = provider
        self.detectedAt = detectedAt
        self.resetAt = resetAt
        self.rawMessage = rawMessage
    }

    public var isFuture: Bool {
        resetAt > Date()
    }

    public var recommendedResumeDate: Date {
        resetAt.addingTimeInterval(3 * 60)
    }
}

public enum ScheduleKind: Codable, Equatable, Hashable, Sendable {
    case once(Date)
    case daily(hour: Int, minute: Int)
    /// weekday: 1 = 周日, 2 = 周一 ... 7 = 周六（与 Calendar.weekday 一致）
    case weekly(weekday: Int, hour: Int, minute: Int)

    public static func launchdWeekday(fromCalendarWeekday weekday: Int) -> Int {
        switch weekday {
        case 1: return 0
        case 2...7: return weekday - 1
        default: return 0
        }
    }

    public func nextFireDate(after reference: Date = Date()) -> Date? {
        let cal = Calendar.current
        switch self {
        case .once(let date):
            return date > reference ? date : nil
        case .daily(let hour, let minute):
            var comps = DateComponents()
            comps.hour = hour
            comps.minute = minute
            comps.second = 0
            return cal.nextDate(after: reference, matching: comps, matchingPolicy: .nextTime)
        case .weekly(let weekday, let hour, let minute):
            var comps = DateComponents()
            comps.weekday = weekday
            comps.hour = hour
            comps.minute = minute
            comps.second = 0
            return cal.nextDate(after: reference, matching: comps, matchingPolicy: .nextTime)
        }
    }
}

public enum DispatchOrder: Codable, Equatable, Hashable, Sendable {
    case parallel
    case serial(delaySeconds: Int)
}

public enum DeliveryMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case queuePreferredWithFallback
    case queueOnly
    case cliResumeOnly

    public var id: String { rawValue }
}

public enum TargetKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case existingSession
    case newTask
    case customCommand

    public var id: String { rawValue }
}

public enum ClaudePermissionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case acceptEdits
    case auto
    case dontAsk
    case plan
    case bypassPermissions

    public var id: String { rawValue }
}

public enum GeminiApprovalMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case `default`
    case autoEdit = "auto_edit"
    case plan
    case yolo

    public var id: String { rawValue }
}

public struct RetryPolicy: Codable, Equatable, Hashable, Sendable {
    public var enabled: Bool
    /// 命中限额仍未解封时的退避分钟间隔，例如 [2, 5, 10]
    public var backoffMinutes: [Int]

    public init(enabled: Bool = true, backoffMinutes: [Int] = [2, 5, 10]) {
        self.enabled = enabled
        self.backoffMinutes = backoffMinutes
    }

    public static let `default` = RetryPolicy()

    public func nextDelayMinutes(afterAttempt attempt: Int) -> Int? {
        guard enabled, attempt >= 0, attempt < backoffMinutes.count else { return nil }
        return backoffMinutes[attempt]
    }
}

public struct TaskTarget: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var provider: ProviderID
    public var kind: TargetKind
    public var threadId: String
    public var threadName: String
    public var cwd: String
    public var reasoningEffort: String
    public var claudePermissionMode: ClaudePermissionMode
    public var geminiApprovalMode: GeminiApprovalMode
    public var customCommandTemplate: String
    public var promptPreview: String
    public var promptFileName: String

    public init(
        id: UUID = UUID(),
        provider: ProviderID = .codex,
        kind: TargetKind = .existingSession,
        threadId: String = "",
        threadName: String,
        cwd: String,
        reasoningEffort: String = "max",
        claudePermissionMode: ClaudePermissionMode = .acceptEdits,
        geminiApprovalMode: GeminiApprovalMode = .autoEdit,
        customCommandTemplate: String = "",
        promptPreview: String,
        promptFileName: String
    ) {
        self.id = id
        self.provider = provider
        self.kind = kind
        self.threadId = threadId
        self.threadName = threadName
        self.cwd = cwd
        self.reasoningEffort = reasoningEffort
        self.claudePermissionMode = claudePermissionMode
        self.geminiApprovalMode = geminiApprovalMode
        self.customCommandTemplate = customCommandTemplate
        self.promptPreview = promptPreview
        self.promptFileName = promptFileName
    }

    enum CodingKeys: String, CodingKey {
        case id, provider, kind, threadId, threadName, cwd, reasoningEffort
        case claudePermissionMode, geminiApprovalMode, customCommandTemplate
        case promptPreview, promptFileName
    }

    /// 兼容旧版 CodexScheduler tasks.json（无 provider / kind / claudePermissionMode 等字段）
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.provider = try c.decodeIfPresent(ProviderID.self, forKey: .provider) ?? .codex
        self.kind = try c.decodeIfPresent(TargetKind.self, forKey: .kind) ?? .existingSession
        self.threadId = try c.decodeIfPresent(String.self, forKey: .threadId) ?? ""
        self.threadName = try c.decode(String.self, forKey: .threadName)
        self.cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? FileManager.default.homeDirectoryForCurrentUser.path
        self.reasoningEffort = try c.decodeIfPresent(String.self, forKey: .reasoningEffort) ?? "max"
        self.claudePermissionMode = try c.decodeIfPresent(ClaudePermissionMode.self, forKey: .claudePermissionMode) ?? .acceptEdits
        self.geminiApprovalMode = try c.decodeIfPresent(GeminiApprovalMode.self, forKey: .geminiApprovalMode) ?? .autoEdit
        self.customCommandTemplate = try c.decodeIfPresent(String.self, forKey: .customCommandTemplate) ?? ""
        self.promptPreview = try c.decodeIfPresent(String.self, forKey: .promptPreview) ?? ""
        self.promptFileName = try c.decode(String.self, forKey: .promptFileName)
    }
}

public struct ScheduledTask: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var enabled: Bool
    public var schedule: ScheduleKind
    public var dispatchOrder: DispatchOrder
    public var deliveryMode: DeliveryMode
    /// 桌面端未运行时，先自动拉起 Codex/ChatGPT 桌面端并等待就绪、激活对应窗口后再投递
    public var autoLaunchCodexDesktop: Bool
    public var reopenChatGPTAfterFallback: Bool
    public var retryPolicy: RetryPolicy
    /// 因睡眠错过原定时点后，允许自动补发的最大延迟分钟数（0 表示不限制）
    public var catchUpWindowMinutes: Int
    public var targets: [TaskTarget]
    public var createdAt: Date
    public var lastRunAt: Date?

    public init(
        id: UUID = UUID(),
        title: String,
        enabled: Bool = true,
        schedule: ScheduleKind,
        dispatchOrder: DispatchOrder = .parallel,
        deliveryMode: DeliveryMode = .queuePreferredWithFallback,
        autoLaunchCodexDesktop: Bool = true,
        reopenChatGPTAfterFallback: Bool = true,
        retryPolicy: RetryPolicy = .default,
        catchUpWindowMinutes: Int = 360,
        targets: [TaskTarget],
        createdAt: Date = Date(),
        lastRunAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.enabled = enabled
        self.schedule = schedule
        self.dispatchOrder = dispatchOrder
        self.deliveryMode = deliveryMode
        self.autoLaunchCodexDesktop = autoLaunchCodexDesktop
        self.reopenChatGPTAfterFallback = reopenChatGPTAfterFallback
        self.retryPolicy = retryPolicy
        self.catchUpWindowMinutes = catchUpWindowMinutes
        self.targets = targets
        self.createdAt = createdAt
        self.lastRunAt = lastRunAt
    }

    enum CodingKeys: String, CodingKey {
        case id, title, enabled, schedule, dispatchOrder, deliveryMode
        case autoLaunchCodexDesktop, reopenChatGPTAfterFallback, retryPolicy, catchUpWindowMinutes
        case targets, createdAt, lastRunAt
    }

    /// 向后兼容旧版 CodexScheduler / PromptBell v0.2 tasks.json
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.enabled = try c.decode(Bool.self, forKey: .enabled)
        self.schedule = try c.decode(ScheduleKind.self, forKey: .schedule)
        self.dispatchOrder = try c.decodeIfPresent(DispatchOrder.self, forKey: .dispatchOrder) ?? .parallel
        self.deliveryMode = try c.decodeIfPresent(DeliveryMode.self, forKey: .deliveryMode) ?? .queuePreferredWithFallback
        self.autoLaunchCodexDesktop = try c.decodeIfPresent(Bool.self, forKey: .autoLaunchCodexDesktop) ?? true
        self.reopenChatGPTAfterFallback = try c.decodeIfPresent(Bool.self, forKey: .reopenChatGPTAfterFallback) ?? true
        self.retryPolicy = try c.decodeIfPresent(RetryPolicy.self, forKey: .retryPolicy) ?? .default
        self.catchUpWindowMinutes = try c.decodeIfPresent(Int.self, forKey: .catchUpWindowMinutes) ?? 360
        self.targets = try c.decode([TaskTarget].self, forKey: .targets)
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.lastRunAt = try c.decodeIfPresent(Date.self, forKey: .lastRunAt)
    }

    public var shortId: String {
        String(id.uuidString.prefix(8)).lowercased()
    }

    public var launchdLabel: String {
        "io.promptbell.task.\(shortId)"
    }

    public var retryLaunchdLabel: String {
        "io.promptbell.retry.\(shortId)"
    }

    public func nextFireDate(after reference: Date = Date()) -> Date? {
        guard enabled else { return nil }
        return schedule.nextFireDate(after: reference)
    }

    public var isOnce: Bool {
        if case .once = schedule { return true }
        return false
    }

    public var involvedProviders: [ProviderID] {
        var seen = Set<ProviderID>()
        var list: [ProviderID] = []
        for t in targets where !seen.contains(t.provider) {
            seen.insert(t.provider)
            list.append(t.provider)
        }
        return list
    }
}

public struct TargetRunResult: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var provider: ProviderID
    public var threadId: String
    public var threadName: String
    public var method: String
    public var exitCode: Int32
    public var consumedConfirmed: Bool
    public var hitUsageLimitAgain: Bool
    public var logPath: String
    public var summary: String

    public init(
        id: UUID = UUID(),
        provider: ProviderID = .codex,
        threadId: String,
        threadName: String,
        method: String,
        exitCode: Int32,
        consumedConfirmed: Bool,
        hitUsageLimitAgain: Bool = false,
        logPath: String,
        summary: String
    ) {
        self.id = id
        self.provider = provider
        self.threadId = threadId
        self.threadName = threadName
        self.method = method
        self.exitCode = exitCode
        self.consumedConfirmed = consumedConfirmed
        self.hitUsageLimitAgain = hitUsageLimitAgain
        self.logPath = logPath
        self.summary = summary
    }

    enum CodingKeys: String, CodingKey {
        case id, provider, threadId, threadName, method, exitCode
        case consumedConfirmed, hitUsageLimitAgain, logPath, summary
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.provider = try c.decodeIfPresent(ProviderID.self, forKey: .provider) ?? .codex
        self.threadId = try c.decode(String.self, forKey: .threadId)
        self.threadName = try c.decode(String.self, forKey: .threadName)
        self.method = try c.decode(String.self, forKey: .method)
        self.exitCode = try c.decode(Int32.self, forKey: .exitCode)
        self.consumedConfirmed = try c.decode(Bool.self, forKey: .consumedConfirmed)
        self.hitUsageLimitAgain = try c.decodeIfPresent(Bool.self, forKey: .hitUsageLimitAgain) ?? false
        self.logPath = try c.decode(String.self, forKey: .logPath)
        self.summary = try c.decode(String.self, forKey: .summary)
    }
}

public struct RunRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var taskId: UUID
    public var taskTitle: String
    public var startedAt: Date
    public var finishedAt: Date
    public var overallSuccess: Bool
    public var retryAttempt: Int
    public var scheduledRetryAt: Date?
    public var logPath: String
    public var targetResults: [TargetRunResult]

    public init(
        id: UUID = UUID(),
        taskId: UUID,
        taskTitle: String,
        startedAt: Date,
        finishedAt: Date,
        overallSuccess: Bool,
        retryAttempt: Int = 0,
        scheduledRetryAt: Date? = nil,
        logPath: String,
        targetResults: [TargetRunResult]
    ) {
        self.id = id
        self.taskId = taskId
        self.taskTitle = taskTitle
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.overallSuccess = overallSuccess
        self.retryAttempt = retryAttempt
        self.scheduledRetryAt = scheduledRetryAt
        self.logPath = logPath
        self.targetResults = targetResults
    }

    enum CodingKeys: String, CodingKey {
        case id, taskId, taskTitle, startedAt, finishedAt, overallSuccess
        case retryAttempt, scheduledRetryAt, logPath, targetResults
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.taskId = try c.decode(UUID.self, forKey: .taskId)
        self.taskTitle = try c.decode(String.self, forKey: .taskTitle)
        self.startedAt = try c.decode(Date.self, forKey: .startedAt)
        self.finishedAt = try c.decode(Date.self, forKey: .finishedAt)
        self.overallSuccess = try c.decode(Bool.self, forKey: .overallSuccess)
        self.retryAttempt = try c.decodeIfPresent(Int.self, forKey: .retryAttempt) ?? 0
        self.scheduledRetryAt = try c.decodeIfPresent(Date.self, forKey: .scheduledRetryAt)
        self.logPath = try c.decode(String.self, forKey: .logPath)
        self.targetResults = try c.decode([TargetRunResult].self, forKey: .targetResults)
    }
}

public struct PromptTemplate: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var content: String

    public init(id: UUID = UUID(), name: String, content: String) {
        self.id = id
        self.name = name
        self.content = content
    }
}

public enum AppLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case zhHans = "zh-Hans"
    case english = "en"

    public var id: String { rawValue }
}

public struct AppPreferences: Codable, Equatable, Sendable {
    public var preventIdleSleep: Bool
    public var language: AppLanguage

    public init(preventIdleSleep: Bool = true, language: AppLanguage = .system) {
        self.preventIdleSleep = preventIdleSleep
        self.language = language
    }

    enum CodingKeys: String, CodingKey {
        case preventIdleSleep, language
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.preventIdleSleep = try c.decodeIfPresent(Bool.self, forKey: .preventIdleSleep) ?? true
        self.language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
    }
}
