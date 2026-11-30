import Foundation

public struct CodexThread: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let cwd: String
    public let model: String
    public let reasoningEffort: String
    public let updatedAt: Date
    public let isPinned: Bool
    public let isLoadedInDesktop: Bool

    public init(
        id: String,
        name: String,
        cwd: String,
        model: String,
        reasoningEffort: String,
        updatedAt: Date,
        isPinned: Bool,
        isLoadedInDesktop: Bool
    ) {
        self.id = id
        self.name = name
        self.cwd = cwd
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.updatedAt = updatedAt
        self.isPinned = isPinned
        self.isLoadedInDesktop = isLoadedInDesktop
    }

    public var shortCwd: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if cwd.hasPrefix(home) {
            return "~" + cwd.dropFirst(home.count)
        }
        return cwd
    }
}

public struct UsageLimitInfo: Codable, Equatable, Sendable {
    public let detectedAt: Date
    public let resetAt: Date
    public let rawMessage: String

    public init(detectedAt: Date, resetAt: Date, rawMessage: String) {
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
    /// weekday: 1 = 周日, 2 = 周一, ..., 7 = 周六 (与 Calendar.weekday 一致)
    case weekly(weekday: Int, hour: Int, minute: Int)

    public var kindTag: String {
        switch self {
        case .once: return "once"
        case .daily: return "daily"
        case .weekly: return "weekly"
        }
    }

    public var displayText: String {
        switch self {
        case .once(let date):
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "MM-dd HH:mm"
            return "单次 · \(f.string(from: date))"
        case .daily(let hour, let minute):
            return String(format: "每日 · %02d:%02d", hour, minute)
        case .weekly(let weekday, let hour, let minute):
            let names = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
            let dayName = (weekday >= 1 && weekday <= 7) ? names[weekday] : "周日"
            return String(format: "每周%@ · %02d:%02d", dayName, hour, minute)
        }
    }

    /// 转换为 launchd StartCalendarInterval 的 Weekday（0 = 周日, 1 = 周一 ... 6 = 周六）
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

    public var displayText: String {
        switch self {
        case .parallel:
            return "并行发送"
        case .serial(let delay):
            return delay > 0 ? "串行（间隔 \(delay) 秒）" : "串行发送"
        }
    }
}

public enum DeliveryMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case queuePreferredWithFallback
    case queueOnly
    case cliResumeOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .queuePreferredWithFallback:
            return "优先桌面端队列（桌面端关闭时自动 CLI 兜底）"
        case .queueOnly:
            return "仅桌面端队列（不自动切换 CLI）"
        case .cliResumeOnly:
            return "仅无界面 CLI 原会话续跑"
        }
    }

    public var shortName: String {
        switch self {
        case .queuePreferredWithFallback: return "队列优先 + 兜底"
        case .queueOnly: return "仅队列"
        case .cliResumeOnly: return "仅 CLI"
        }
    }
}

public struct TaskTarget: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var threadId: String
    public var threadName: String
    public var cwd: String
    public var reasoningEffort: String
    public var promptPreview: String
    public var promptFileName: String

    public init(
        id: UUID = UUID(),
        threadId: String,
        threadName: String,
        cwd: String,
        reasoningEffort: String = "max",
        promptPreview: String,
        promptFileName: String
    ) {
        self.id = id
        self.threadId = threadId
        self.threadName = threadName
        self.cwd = cwd
        self.reasoningEffort = reasoningEffort
        self.promptPreview = promptPreview
        self.promptFileName = promptFileName
    }
}

public struct ScheduledTask: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var enabled: Bool
    public var schedule: ScheduleKind
    public var dispatchOrder: DispatchOrder
    public var deliveryMode: DeliveryMode
    public var reopenChatGPTAfterFallback: Bool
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
        reopenChatGPTAfterFallback: Bool = true,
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
        self.reopenChatGPTAfterFallback = reopenChatGPTAfterFallback
        self.targets = targets
        self.createdAt = createdAt
        self.lastRunAt = lastRunAt
    }

    public var shortId: String {
        String(id.uuidString.prefix(8)).lowercased()
    }

    public var launchdLabel: String {
        "io.codexscheduler.task.\(shortId)"
    }

    public func nextFireDate(after reference: Date = Date()) -> Date? {
        guard enabled else { return nil }
        return schedule.nextFireDate(after: reference)
    }

    public var isOnce: Bool {
        if case .once = schedule { return true }
        return false
    }
}

public struct TargetRunResult: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var threadId: String
    public var threadName: String
    public var method: String
    public var exitCode: Int32
    public var consumedConfirmed: Bool
    public var logPath: String
    public var summary: String

    public init(
        id: UUID = UUID(),
        threadId: String,
        threadName: String,
        method: String,
        exitCode: Int32,
        consumedConfirmed: Bool,
        logPath: String,
        summary: String
    ) {
        self.id = id
        self.threadId = threadId
        self.threadName = threadName
        self.method = method
        self.exitCode = exitCode
        self.consumedConfirmed = consumedConfirmed
        self.logPath = logPath
        self.summary = summary
    }
}

public struct RunRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var taskId: UUID
    public var taskTitle: String
    public var startedAt: Date
    public var finishedAt: Date
    public var overallSuccess: Bool
    public var logPath: String
    public var targetResults: [TargetRunResult]

    public init(
        id: UUID = UUID(),
        taskId: UUID,
        taskTitle: String,
        startedAt: Date,
        finishedAt: Date,
        overallSuccess: Bool,
        logPath: String,
        targetResults: [TargetRunResult]
    ) {
        self.id = id
        self.taskId = taskId
        self.taskTitle = taskTitle
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.overallSuccess = overallSuccess
        self.logPath = logPath
        self.targetResults = targetResults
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

public struct AppPreferences: Codable, Equatable, Sendable {
    public var preventIdleSleep: Bool

    public init(preventIdleSleep: Bool = true) {
        self.preventIdleSleep = preventIdleSleep
    }
}
