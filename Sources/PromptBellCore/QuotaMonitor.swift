import Foundation
import SQLite3

public enum QuotaTelemetrySource: String, Codable, Equatable, Sendable {
    /// 来自官方 CLI 本地落盘的精确额度遥测（例如 Codex rollout rate_limits）
    case officialTelemetry
    /// 来自本地报错日志解析出的硬限额拦截事件
    case limitEventLog
    /// 基于本地会话日志统计的 Token / 轮次推算
    case localLogEstimate
}

public struct QuotaWindowMetric: Codable, Equatable, Sendable {
    public let label: String
    public let windowMinutes: Int
    public let usedPercent: Double
    public let resetsAt: Date?

    public init(label: String, windowMinutes: Int, usedPercent: Double, resetsAt: Date?) {
        self.label = label
        self.windowMinutes = windowMinutes
        self.usedPercent = min(100, max(0, usedPercent))
        self.resetsAt = resetsAt
    }

    public var remainingPercent: Double {
        max(0, 100 - usedPercent)
    }

    public func isResetPassed(at now: Date = Date()) -> Bool {
        guard let resetsAt else { return false }
        return resetsAt <= now
    }
}

public struct DailyUsageBucket: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let date: Date
    public let tokens: Int
    public let turns: Int

    public init(id: String, date: Date, tokens: Int, turns: Int) {
        self.id = id
        self.date = date
        self.tokens = tokens
        self.turns = turns
    }
}

public struct TokenBreakdown: Codable, Equatable, Sendable {
    public let inputTokens: Int
    public let outputTokens: Int
    public let cacheReadTokens: Int
    public let cacheWriteTokens: Int

    public init(
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheReadTokens: Int = 0,
        cacheWriteTokens: Int = 0
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
    }

    public var totalTokens: Int {
        inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens
    }

    public static let zero = TokenBreakdown()
}

public struct ProviderQuotaSnapshot: Identifiable, Codable, Equatable, Sendable {
    public var id: ProviderID { provider }
    public let provider: ProviderID
    public let installed: Bool
    public let source: QuotaTelemetrySource
    public let planType: String?
    public let creditsBalance: String?
    public let primaryWindow: QuotaWindowMetric?
    public let secondaryWindow: QuotaWindowMetric?
    public let activeLimit: UsageLimitInfo?
    public let localWindowStart: Date?
    public let localWindowEndsAt: Date?
    public let windowTokens: Int
    public let windowTurns: Int
    public let todayTokens: Int
    public let todayTurns: Int
    public let todayBreakdown: TokenBreakdown
    public let dailyBuckets: [DailyUsageBucket]
    public let topModels: [String]
    public let lastSampledAt: Date?
    /// 聚合附带来源统计（例如 Gemini 卡片额外聚合的 Antigravity 本地对话与用量）
    public let companionSourceName: String?
    public let companionTodayTurns: Int
    public let companionTodayTokens: Int
    public let companionConversationCount: Int

    public init(
        provider: ProviderID,
        installed: Bool,
        source: QuotaTelemetrySource,
        planType: String? = nil,
        creditsBalance: String? = nil,
        primaryWindow: QuotaWindowMetric? = nil,
        secondaryWindow: QuotaWindowMetric? = nil,
        activeLimit: UsageLimitInfo? = nil,
        localWindowStart: Date? = nil,
        localWindowEndsAt: Date? = nil,
        windowTokens: Int = 0,
        windowTurns: Int = 0,
        todayTokens: Int = 0,
        todayTurns: Int = 0,
        todayBreakdown: TokenBreakdown = .zero,
        dailyBuckets: [DailyUsageBucket] = [],
        topModels: [String] = [],
        lastSampledAt: Date? = nil,
        companionSourceName: String? = nil,
        companionTodayTurns: Int = 0,
        companionTodayTokens: Int = 0,
        companionConversationCount: Int = 0
    ) {
        self.provider = provider
        self.installed = installed
        self.source = source
        self.planType = planType
        self.creditsBalance = creditsBalance
        self.primaryWindow = primaryWindow
        self.secondaryWindow = secondaryWindow
        self.activeLimit = activeLimit
        self.localWindowStart = localWindowStart
        self.localWindowEndsAt = localWindowEndsAt
        self.windowTokens = windowTokens
        self.windowTurns = windowTurns
        self.todayTokens = todayTokens
        self.todayTurns = todayTurns
        self.todayBreakdown = todayBreakdown
        self.dailyBuckets = dailyBuckets
        self.topModels = topModels
        self.lastSampledAt = lastSampledAt
        self.companionSourceName = companionSourceName
        self.companionTodayTurns = companionTodayTurns
        self.companionTodayTokens = companionTodayTokens
        self.companionConversationCount = companionConversationCount
    }

    /// 主窗口「已使用 %」（用于内部判断）
    public func effectivePrimaryUsedPercent(at now: Date = Date()) -> Double? {
        if let activeLimit, activeLimit.resetAt > now {
            return 100.0
        }
        guard let primary = primaryWindow else { return nil }
        if primary.isResetPassed(at: now) {
            return 0.0
        }
        return primary.usedPercent
    }

    /// 主窗口「剩余可用 %」（与官方 ChatGPT/Codex 一致：100% = 满额可用绿，0% = 已用完红）
    public func effectivePrimaryRemainingPercent(at now: Date = Date()) -> Double? {
        guard let used = effectivePrimaryUsedPercent(at: now) else { return nil }
        return max(0, min(100, 100.0 - used))
    }

    /// 次级窗口（如 7 天周窗口）「剩余可用 %」
    public func effectiveSecondaryRemainingPercent(at now: Date = Date()) -> Double? {
        guard let sec = secondaryWindow else { return nil }
        if sec.isResetPassed(at: now) {
            return 100.0
        }
        return sec.remainingPercent
    }

    /// 采样后若已过原定重置时刻且无新会话写入，标记为窗口已重置待新对话刷新
    public func isPrimaryStaleAfterReset(at now: Date = Date()) -> Bool {
        if let activeLimit, activeLimit.resetAt > now { return false }
        guard let primary = primaryWindow else { return false }
        return primary.isResetPassed(at: now)
    }

    public func effectivePrimaryResetDate(at now: Date = Date()) -> Date? {
        if let activeLimit, activeLimit.resetAt > now {
            return activeLimit.resetAt
        }
        if let primary = primaryWindow, let reset = primary.resetsAt, reset > now {
            return reset
        }
        if let end = localWindowEndsAt, end > now {
            return end
        }
        return nil
    }

    public func recommendedResumeDate(at now: Date = Date()) -> Date? {
        guard let reset = effectivePrimaryResetDate(at: now) else { return nil }
        return reset.addingTimeInterval(3 * 60)
    }
}

/// 纯本地只读额度与用量遥测采集器（零网络请求、不读取账号凭据、不探测私有本地服务）
public final class QuotaMonitor: Sendable {
    public let paths: AppPaths
    private let registry: ProviderRegistry
    private let store: TaskStore

    public init(paths: AppPaths = .default) {
        self.paths = paths
        self.registry = ProviderRegistry(paths: paths)
        self.store = TaskStore(paths: paths)
    }

    public func collectAllSnapshots(
        providerStatuses: [ProviderStatus]? = nil,
        now: Date = Date()
    ) -> [ProviderQuotaSnapshot] {
        let statusMap: [ProviderID: ProviderStatus]
        if let statuses = providerStatuses {
            statusMap = Dictionary(uniqueKeysWithValues: statuses.map { ($0.provider, $0) })
        } else {
            statusMap = [:]
        }

        return [
            collectCodexSnapshot(status: statusMap[.codex], now: now),
            collectClaudeSnapshot(status: statusMap[.claudeCode], now: now),
            collectGeminiSnapshot(status: statusMap[.geminiCLI], now: now)
        ]
    }

    // MARK: - Codex Official Telemetry + SQLite Activity

    public func collectCodexSnapshot(status: ProviderStatus? = nil, now: Date = Date()) -> ProviderQuotaSnapshot {
        let installed = status?.installed ?? registry.codex.isInstalled()
        let activeLimit = (status?.usageLimit ?? registry.codex.detectLatestUsageLimit(lookbackHours: 24))
            .flatMap { $0.resetAt > now ? $0 : nil }

        let telemetry = readLatestCodexRateLimits(now: now)
        let activity = readCodexSQLiteActivity(now: now)

        let source: QuotaTelemetrySource
        if telemetry != nil {
            source = .officialTelemetry
        } else if activeLimit != nil {
            source = .limitEventLog
        } else {
            source = .localLogEstimate
        }

        var primary = telemetry?.primary
        if let limit = activeLimit {
            if primary == nil || (telemetry?.sampledAt ?? .distantPast) <= limit.detectedAt {
                primary = QuotaWindowMetric(
                    label: "5h",
                    windowMinutes: 300,
                    usedPercent: 100.0,
                    resetsAt: limit.resetAt
                )
            }
        }

        return ProviderQuotaSnapshot(
            provider: .codex,
            installed: installed,
            source: source,
            planType: telemetry?.planType,
            creditsBalance: telemetry?.creditsBalance,
            primaryWindow: primary,
            secondaryWindow: telemetry?.secondary,
            activeLimit: activeLimit,
            windowTokens: activity.windowTokens,
            windowTurns: activity.windowTurns,
            todayTokens: activity.todayTokens,
            todayTurns: activity.todayTurns,
            todayBreakdown: TokenBreakdown(inputTokens: activity.todayTokens),
            dailyBuckets: activity.dailyBuckets,
            topModels: activity.topModels,
            lastSampledAt: maxDate(telemetry?.sampledAt, activeLimit?.detectedAt)
        )
    }

    public struct CodexRateLimitSample: Equatable, Sendable {
        public let sampledAt: Date
        public let planType: String?
        public let creditsBalance: String?
        public let primary: QuotaWindowMetric?
        public let secondary: QuotaWindowMetric?

        public init(
            sampledAt: Date,
            planType: String?,
            creditsBalance: String?,
            primary: QuotaWindowMetric?,
            secondary: QuotaWindowMetric?
        ) {
            self.sampledAt = sampledAt
            self.planType = planType
            self.creditsBalance = creditsBalance
            self.primary = primary
            self.secondary = secondary
        }
    }

    /// 从 Codex rollout JSONL 片段中提取最新的有效 rate_limits（含 primary / secondary）
    public static func parseCodexRateLimits(fromJSONLText text: String) -> CodexRateLimitSample? {
        var best: CodexRateLimitSample?
        let isoFrac = makeISOFormatter(fractional: true)
        let isoPlain = makeISOFormatter(fractional: false)

        for rawLine in text.split(separator: "\n") {
            guard rawLine.contains("\"rate_limits\"") else { continue }
            guard let data = rawLine.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = obj["payload"] as? [String: Any],
                  let rl = payload["rate_limits"] as? [String: Any] else {
                continue
            }

            let primaryDict = rl["primary"] as? [String: Any]
            let secondaryDict = rl["secondary"] as? [String: Any]
            guard primaryDict != nil || secondaryDict != nil else { continue }

            let tsStr = obj["timestamp"] as? String ?? ""
            let sampledAt = isoFrac.date(from: tsStr) ?? isoPlain.date(from: tsStr) ?? Date()

            let primary = primaryDict.flatMap { parseWindowMetric($0, defaultLabel: "5h", defaultMinutes: 300) }
            let secondary = secondaryDict.flatMap { parseWindowMetric($0, defaultLabel: "7d", defaultMinutes: 10080) }
            guard primary != nil || secondary != nil else { continue }

            let planType = rl["plan_type"] as? String
            var creditsBalance: String?
            if let credits = rl["credits"] as? [String: Any] {
                if let unlimited = credits["unlimited"] as? Bool, unlimited {
                    creditsBalance = "Unlimited"
                } else if let hasCredits = credits["has_credits"] as? Bool, hasCredits,
                          let bal = credits["balance"] as? String, !bal.isEmpty {
                    creditsBalance = bal
                }
            }

            let candidate = CodexRateLimitSample(
                sampledAt: sampledAt,
                planType: planType,
                creditsBalance: creditsBalance,
                primary: primary,
                secondary: secondary
            )
            if let existing = best {
                if candidate.sampledAt > existing.sampledAt {
                    best = candidate
                } else if abs(candidate.sampledAt.timeIntervalSince(existing.sampledAt)) < 120,
                          let cPct = candidate.primary?.usedPercent,
                          let ePct = existing.primary?.usedPercent,
                          cPct > ePct {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }
        return best
    }

    private static func parseWindowMetric(_ dict: [String: Any], defaultLabel: String, defaultMinutes: Int) -> QuotaWindowMetric? {
        let pct: Double
        if let d = dict["used_percent"] as? Double {
            pct = d
        } else if let n = dict["used_percent"] as? NSNumber {
            pct = n.doubleValue
        } else {
            return nil
        }

        let mins = (dict["window_minutes"] as? Int) ?? (dict["window_minutes"] as? NSNumber)?.intValue ?? defaultMinutes
        let label: String
        if mins >= 1440 {
            label = "\(mins / 1440)d"
        } else if mins >= 60 {
            label = "\(mins / 60)h"
        } else {
            label = defaultLabel
        }

        let resetsAt: Date?
        if let epoch = dict["resets_at"] as? Double, epoch > 0 {
            resetsAt = Date(timeIntervalSince1970: epoch)
        } else if let epochInt = dict["resets_at"] as? Int64, epochInt > 0 {
            resetsAt = Date(timeIntervalSince1970: TimeInterval(epochInt))
        } else if let num = dict["resets_at"] as? NSNumber, num.doubleValue > 0 {
            resetsAt = Date(timeIntervalSince1970: num.doubleValue)
        } else {
            resetsAt = nil
        }

        return QuotaWindowMetric(label: label, windowMinutes: mins, usedPercent: pct, resetsAt: resetsAt)
    }

    private func readLatestCodexRateLimits(now: Date) -> CodexRateLimitSample? {
        let fm = FileManager.default
        let root = paths.codexSessionsDirectory
        guard fm.fileExists(atPath: root.path) else { return nil }

        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let cutoff = now.addingTimeInterval(-14 * 86400)
        var candidates: [(url: URL, mtime: Date)] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "jsonl" else { continue }
            guard let vals = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  vals.isRegularFile == true,
                  let mtime = vals.contentModificationDate,
                  mtime >= cutoff else {
                continue
            }
            candidates.append((fileURL, mtime))
        }

        candidates.sort { $0.mtime > $1.mtime }

        var newest: CodexRateLimitSample?
        for item in candidates.prefix(8) {
            if let newest, item.mtime < newest.sampledAt.addingTimeInterval(-3600) {
                break
            }
            guard let tail = Self.readTailText(url: item.url, maxBytes: 1_572_864) else { continue }
            if let sample = Self.parseCodexRateLimits(fromJSONLText: tail) {
                if let current = newest {
                    if sample.sampledAt > current.sampledAt {
                        newest = sample
                    } else if abs(sample.sampledAt.timeIntervalSince(current.sampledAt)) < 120,
                              let sPct = sample.primary?.usedPercent,
                              let cPct = current.primary?.usedPercent,
                              sPct > cPct {
                        newest = sample
                    }
                } else {
                    newest = sample
                }
            }
        }
        return newest
    }

    private struct SQLiteActivity {
        var windowTokens: Int = 0
        var windowTurns: Int = 0
        var todayTokens: Int = 0
        var todayTurns: Int = 0
        var dailyBuckets: [DailyUsageBucket] = []
        var topModels: [String] = []
    }

    private func readCodexSQLiteActivity(now: Date) -> SQLiteActivity {
        let cal = Calendar.current
        let daySlots = Self.last7DayKeys(now: now, calendar: cal)
        var turnsByDay: [String: Int] = [:]
        var tokensByDay: [String: Int] = [:]
        var windowTurns = 0
        var todayTurns = 0
        var windowTokens = 0
        var todayTokens = 0
        var modelCounts: [String: Int] = [:]

        let startOf7d = daySlots.first?.date ?? now.addingTimeInterval(-7 * 86400)
        let startOfToday = cal.startOfDay(for: now)
        let window5hCutoff = now.addingTimeInterval(-5 * 3600)
        let dayFmt = Self.dayKeyFormatter()

        let historyPath = paths.codexThreadHistoryDB.path
        if FileManager.default.fileExists(atPath: historyPath) {
            var db: OpaquePointer?
            if sqlite3_open_v2(historyPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db {
                defer { sqlite3_close(db) }
                sqlite3_busy_timeout(db, 3000)
                let sql = "SELECT started_at FROM thread_turns WHERE started_at >= ?;"
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                    defer { sqlite3_finalize(stmt) }
                    sqlite3_bind_int64(stmt, 1, Int64(startOf7d.timeIntervalSince1970))
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let ts = sqlite3_column_int64(stmt, 0)
                        guard ts > 0 else { continue }
                        let dt = Date(timeIntervalSince1970: TimeInterval(ts))
                        let key = dayFmt.string(from: dt)
                        turnsByDay[key, default: 0] += 1
                        if dt >= startOfToday { todayTurns += 1 }
                        if dt >= window5hCutoff { windowTurns += 1 }
                    }
                }
            }
        }

        let statePath = paths.codexStateDB.path
        if FileManager.default.fileExists(atPath: statePath) {
            var db: OpaquePointer?
            if sqlite3_open_v2(statePath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db {
                defer { sqlite3_close(db) }
                sqlite3_busy_timeout(db, 1500)
                let sql = """
                SELECT updated_at, COALESCE(tokens_used, 0), COALESCE(model, '')
                FROM threads
                WHERE archived = 0 AND updated_at >= ?
                """
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                    defer { sqlite3_finalize(stmt) }
                    sqlite3_bind_int64(stmt, 1, Int64(startOf7d.timeIntervalSince1970))
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let ts = sqlite3_column_int64(stmt, 0)
                        let toks = Int(sqlite3_column_int64(stmt, 1))
                        let model = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                        let dt = Date(timeIntervalSince1970: TimeInterval(ts))
                        let key = dayFmt.string(from: dt)
                        tokensByDay[key, default: 0] += max(0, toks)
                        if dt >= startOfToday { todayTokens += max(0, toks) }
                        if dt >= window5hCutoff { windowTokens += max(0, toks) }
                        if !model.isEmpty { modelCounts[model, default: 0] += 1 }
                    }
                }
            }
        }

        let buckets = daySlots.map { slot in
            DailyUsageBucket(
                id: slot.key,
                date: slot.date,
                tokens: tokensByDay[slot.key] ?? 0,
                turns: turnsByDay[slot.key] ?? 0
            )
        }
        let topModels = modelCounts.sorted { $0.value > $1.value }.prefix(3).map(\.key)

        return SQLiteActivity(
            windowTokens: windowTokens,
            windowTurns: windowTurns,
            todayTokens: todayTokens,
            todayTurns: todayTurns,
            dailyBuckets: buckets,
            topModels: topModels
        )
    }

    // MARK: - Claude Code Local Usage & 5h Window Telemetry

    public func collectClaudeSnapshot(status: ProviderStatus? = nil, now: Date = Date()) -> ProviderQuotaSnapshot {
        let installed = status?.installed ?? registry.claudeCode.isInstalled()
        let activeLimit = (status?.usageLimit ?? registry.claudeCode.detectLatestUsageLimit(lookbackHours: 24))
            .flatMap { $0.resetAt > now ? $0 : nil }

        let fm = FileManager.default
        let root = paths.claudeProjectsDirectory
        let cal = Calendar.current
        let daySlots = Self.last7DayKeys(now: now, calendar: cal)
        let cutoff = daySlots.first?.date ?? now.addingTimeInterval(-7 * 86400)

        var combinedTextBlocks: [String] = []
        if let projectDirs = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            var recentFiles: [(url: URL, mtime: Date)] = []
            for dir in projectDirs {
                guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                guard let files = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for f in files where f.pathExtension == "jsonl" {
                    guard let vals = try? f.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                          vals.isRegularFile == true,
                          let mtime = vals.contentModificationDate,
                          mtime >= cutoff else { continue }
                    recentFiles.append((f, mtime))
                }
            }
            recentFiles.sort { $0.mtime > $1.mtime }
            for item in recentFiles.prefix(24) {
                if let text = Self.readTailText(url: item.url, maxBytes: 2_097_152) {
                    combinedTextBlocks.append(text)
                }
            }
        }

        let parsed = Self.parseClaudeUsage(fromJSONLBlocks: combinedTextBlocks, now: now, calendar: cal)

        let source: QuotaTelemetrySource = activeLimit != nil ? .limitEventLog : .localLogEstimate
        let primaryWindow: QuotaWindowMetric? = activeLimit.map {
            QuotaWindowMetric(label: "5h", windowMinutes: 300, usedPercent: 100.0, resetsAt: $0.resetAt)
        }

        return ProviderQuotaSnapshot(
            provider: .claudeCode,
            installed: installed,
            source: source,
            primaryWindow: primaryWindow,
            activeLimit: activeLimit,
            localWindowStart: parsed.windowStart,
            localWindowEndsAt: parsed.windowEnd,
            windowTokens: parsed.windowTokens,
            windowTurns: parsed.windowTurns,
            todayTokens: parsed.todayTokens,
            todayTurns: parsed.todayTurns,
            todayBreakdown: parsed.todayBreakdown,
            dailyBuckets: parsed.dailyBuckets,
            topModels: parsed.topModels,
            lastSampledAt: maxDate(parsed.lastSampledAt, activeLimit?.detectedAt)
        )
    }

    public struct ParsedLocalUsage: Equatable, Sendable {
        public let windowStart: Date?
        public let windowEnd: Date?
        public let windowTokens: Int
        public let windowTurns: Int
        public let todayTokens: Int
        public let todayTurns: Int
        public let todayBreakdown: TokenBreakdown
        public let dailyBuckets: [DailyUsageBucket]
        public let topModels: [String]
        public let lastSampledAt: Date?
    }

    /// 精确汇总 Claude Code JSONL 中的 assistant usage（自动按 message.id / requestId 去重）
    public static func parseClaudeUsage(
        fromJSONLBlocks blocks: [String],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ParsedLocalUsage {
        let daySlots = last7DayKeys(now: now, calendar: calendar)
        let cutoff7d = daySlots.first?.date ?? now.addingTimeInterval(-7 * 86400)
        let startOfToday = calendar.startOfDay(for: now)
        let window5hCutoff = now.addingTimeInterval(-5 * 3600)
        let dayFmt = dayKeyFormatter()
        let isoFrac = makeISOFormatter(fractional: true)
        let isoPlain = makeISOFormatter(fractional: false)

        var seenMessageIds = Set<String>()
        var tokensByDay: [String: Int] = [:]
        var turnsByDay: [String: Int] = [:]
        var modelCounts: [String: Int] = [:]

        var windowTokens = 0
        var windowTurns = 0
        var earliestIn5h: Date?
        var todayTokens = 0
        var todayTurns = 0
        var todayInput = 0
        var todayOutput = 0
        var todayCacheRead = 0
        var todayCacheWrite = 0
        var lastSampled: Date?

        for block in blocks {
            for rawLine in block.split(separator: "\n") {
                guard rawLine.contains("\"assistant\""), rawLine.contains("\"usage\"") else { continue }
                guard let data = rawLine.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      (obj["type"] as? String) == "assistant",
                      let msg = obj["message"] as? [String: Any],
                      let usage = msg["usage"] as? [String: Any] else {
                    continue
                }

                let model = msg["model"] as? String ?? ""
                if model == "<synthetic>" { continue }

                if let msgId = (msg["id"] as? String) ?? (obj["requestId"] as? String), !msgId.isEmpty {
                    if !seenMessageIds.insert(msgId).inserted { continue }
                }

                let tsStr = obj["timestamp"] as? String ?? ""
                guard let ts = isoFrac.date(from: tsStr) ?? isoPlain.date(from: tsStr),
                      ts >= cutoff7d else {
                    continue
                }

                let inp = intValue(usage["input_tokens"])
                let out = intValue(usage["output_tokens"])
                let cRead = intValue(usage["cache_read_input_tokens"])
                let cWrite = intValue(usage["cache_creation_input_tokens"])
                let total = inp + out + cRead + cWrite
                if total == 0 { continue }

                let key = dayFmt.string(from: ts)
                tokensByDay[key, default: 0] += total
                turnsByDay[key, default: 0] += 1
                if !model.isEmpty { modelCounts[model, default: 0] += 1 }
                if lastSampled == nil || ts > lastSampled! { lastSampled = ts }

                if ts >= startOfToday {
                    todayTokens += total
                    todayTurns += 1
                    todayInput += inp
                    todayOutput += out
                    todayCacheRead += cRead
                    todayCacheWrite += cWrite
                }

                if ts >= window5hCutoff {
                    windowTokens += total
                    windowTurns += 1
                    if earliestIn5h == nil || ts < earliestIn5h! {
                        earliestIn5h = ts
                    }
                }
            }
        }

        let buckets = daySlots.map { slot in
            DailyUsageBucket(
                id: slot.key,
                date: slot.date,
                tokens: tokensByDay[slot.key] ?? 0,
                turns: turnsByDay[slot.key] ?? 0
            )
        }

        return ParsedLocalUsage(
            windowStart: earliestIn5h,
            windowEnd: earliestIn5h?.addingTimeInterval(5 * 3600),
            windowTokens: windowTokens,
            windowTurns: windowTurns,
            todayTokens: todayTokens,
            todayTurns: todayTurns,
            todayBreakdown: TokenBreakdown(
                inputTokens: todayInput,
                outputTokens: todayOutput,
                cacheReadTokens: todayCacheRead,
                cacheWriteTokens: todayCacheWrite
            ),
            dailyBuckets: buckets,
            topModels: modelCounts.sorted { $0.value > $1.value }.prefix(3).map(\.key),
            lastSampledAt: lastSampled
        )
    }

    // MARK: - Gemini CLI + Google Antigravity Local Telemetry

    /// 解析 Google Antigravity 公开对话日志 transcript.jsonl 中的 PLANNER_RESPONSE 用量记录
    public static func parseAntigravityTranscriptUsage(
        fromJSONLBlocks blocks: [String],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ParsedLocalUsage {
        let daySlots = last7DayKeys(now: now, calendar: calendar)
        let cutoff7d = daySlots.first?.date ?? now.addingTimeInterval(-7 * 86400)
        let startOfToday = calendar.startOfDay(for: now)
        let window5hCutoff = now.addingTimeInterval(-5 * 3600)
        let dayFmt = dayKeyFormatter()
        let isoFrac = makeISOFormatter(fractional: true)
        let isoPlain = makeISOFormatter(fractional: false)

        var tokensByDay: [String: Int] = [:]
        var turnsByDay: [String: Int] = [:]
        var modelCounts: [String: Int] = [:]

        var windowTokens = 0
        var windowTurns = 0
        var earliestIn5h: Date?
        var todayTokens = 0
        var todayTurns = 0
        var todayInput = 0
        var todayOutput = 0
        var todayCacheRead = 0
        var lastSampled: Date?

        for block in blocks {
            for rawLine in block.split(separator: "\n") {
                guard rawLine.contains("\"PLANNER_RESPONSE\"") else { continue }
                guard let data = rawLine.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      (obj["type"] as? String) == "PLANNER_RESPONSE" else {
                    continue
                }

                let tsStr = obj["created_at"] as? String ?? ""
                guard let ts = isoFrac.date(from: tsStr) ?? isoPlain.date(from: tsStr),
                      ts >= cutoff7d else {
                    continue
                }

                let inp = intValue(obj["input_tokens"])
                let out = intValue(obj["output_tokens"])
                let cRead = intValue(obj["cache_read_tokens"])
                let total = inp + out + cRead
                if total == 0 { continue }

                let model = (obj["model"] as? String) ?? ""
                let key = dayFmt.string(from: ts)
                tokensByDay[key, default: 0] += total
                turnsByDay[key, default: 0] += 1
                if !model.isEmpty { modelCounts[model, default: 0] += 1 }
                if lastSampled == nil || ts > lastSampled! { lastSampled = ts }

                if ts >= startOfToday {
                    todayTokens += total
                    todayTurns += 1
                    todayInput += inp
                    todayOutput += out
                    todayCacheRead += cRead
                }

                if ts >= window5hCutoff {
                    windowTokens += total
                    windowTurns += 1
                    if earliestIn5h == nil || ts < earliestIn5h! {
                        earliestIn5h = ts
                    }
                }
            }
        }

        let buckets = daySlots.map { slot in
            DailyUsageBucket(
                id: slot.key,
                date: slot.date,
                tokens: tokensByDay[slot.key] ?? 0,
                turns: turnsByDay[slot.key] ?? 0
            )
        }

        return ParsedLocalUsage(
            windowStart: earliestIn5h,
            windowEnd: earliestIn5h?.addingTimeInterval(5 * 3600),
            windowTokens: windowTokens,
            windowTurns: windowTurns,
            todayTokens: todayTokens,
            todayTurns: todayTurns,
            todayBreakdown: TokenBreakdown(
                inputTokens: todayInput,
                outputTokens: todayOutput,
                cacheReadTokens: todayCacheRead,
                cacheWriteTokens: 0
            ),
            dailyBuckets: buckets,
            topModels: modelCounts.sorted { $0.value > $1.value }.prefix(3).map(\.key),
            lastSampledAt: lastSampled
        )
    }

    public func collectGeminiSnapshot(status: ProviderStatus? = nil, now: Date = Date()) -> ProviderQuotaSnapshot {
        let fm = FileManager.default
        let cal = Calendar.current
        let daySlots = Self.last7DayKeys(now: now, calendar: cal)
        let cutoff7d = daySlots.first?.date ?? now.addingTimeInterval(-7 * 86400)
        let startOfToday = cal.startOfDay(for: now)
        let window5hCutoff = now.addingTimeInterval(-5 * 3600)
        let dayFmt = Self.dayKeyFormatter()
        let isoFrac = Self.makeISOFormatter(fractional: true)
        let isoPlain = Self.makeISOFormatter(fractional: false)

        var tokensByDay: [String: Int] = [:]
        var turnsByDay: [String: Int] = [:]
        var modelCounts: [String: Int] = [:]
        var windowTokens = 0
        var windowTurns = 0
        var earliestIn5h: Date?
        var todayTokens = 0
        var todayTurns = 0
        var todayInput = 0
        var todayOutput = 0
        var todayCacheRead = 0
        var lastSampled: Date?

        // 1. 扫描 Gemini CLI 本地会话日志
        if let projectDirs = try? fm.contentsOfDirectory(
            at: paths.geminiTmpDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for dir in projectDirs {
                let chatsDir = dir.appendingPathComponent("chats", isDirectory: true)
                guard let files = try? fm.contentsOfDirectory(
                    at: chatsDir,
                    includingPropertiesForKeys: [.contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }

                for f in files where f.pathExtension == "jsonl" && f.lastPathComponent.hasPrefix("session-") {
                    guard let mtime = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                          mtime >= cutoff7d else { continue }
                    guard let text = Self.readTailText(url: f, maxBytes: 1_048_576) else { continue }

                    for rawLine in text.split(separator: "\n") {
                        guard let data = rawLine.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

                        var messages: [[String: Any]] = []
                        if let setObj = obj["$set"] as? [String: Any], let arr = setObj["messages"] as? [[String: Any]] {
                            messages = arr
                        } else {
                            messages = [obj]
                        }

                        for msg in messages {
                            let type = (msg["type"] as? String) ?? ""
                            guard type == "gemini" || type == "model" || type == "assistant" else { continue }
                            let tsStr = msg["timestamp"] as? String ?? ""
                            let ts = isoFrac.date(from: tsStr) ?? isoPlain.date(from: tsStr) ?? mtime
                            guard ts >= cutoff7d else { continue }

                            var tok = 0
                            var inp = 0
                            var out = 0
                            if let tokensDict = msg["tokens"] as? [String: Any] {
                                inp = Self.intValue(tokensDict["input"])
                                out = Self.intValue(tokensDict["output"]) + Self.intValue(tokensDict["thoughts"])
                                tok = Self.intValue(tokensDict["total"])
                                if tok == 0 { tok = inp + out }
                            }
                            if tok == 0 {
                                let contentStr = (msg["content"] as? String) ?? ""
                                tok = max(120, contentStr.utf8.count / 3)
                                out = tok
                            }
                            if let model = msg["model"] as? String, !model.isEmpty {
                                modelCounts[model, default: 0] += 1
                            }

                            let key = dayFmt.string(from: ts)
                            tokensByDay[key, default: 0] += tok
                            turnsByDay[key, default: 0] += 1
                            if lastSampled == nil || ts > lastSampled! { lastSampled = ts }
                            if ts >= startOfToday {
                                todayTokens += tok
                                todayTurns += 1
                                todayInput += inp
                                todayOutput += out
                            }
                            if ts >= window5hCutoff {
                                windowTokens += tok
                                windowTurns += 1
                                if earliestIn5h == nil || ts < earliestIn5h! { earliestIn5h = ts }
                            }
                        }
                    }
                }
            }
        }

        // 2. 只读聚合 Google Antigravity 公开对话日志（~/.gemini/antigravity/brain/*/.system_generated/logs/transcript.jsonl）
        var agBlocks: [String] = []
        var agConvCount = 0
        if let convDirs = try? fm.contentsOfDirectory(
            at: paths.antigravityBrainDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            var recentTranscripts: [(url: URL, mtime: Date)] = []
            for dir in convDirs {
                guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                agConvCount += 1
                let transcriptURL = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                if let mtime = try? transcriptURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   mtime >= cutoff7d {
                    recentTranscripts.append((transcriptURL, mtime))
                }
            }
            recentTranscripts.sort { $0.mtime > $1.mtime }
            for item in recentTranscripts.prefix(24) {
                if let text = Self.readTailText(url: item.url, maxBytes: 1_572_864) {
                    agBlocks.append(text)
                }
            }
        }

        let agParsed = Self.parseAntigravityTranscriptUsage(fromJSONLBlocks: agBlocks, now: now, calendar: cal)
        for bucket in agParsed.dailyBuckets {
            tokensByDay[bucket.id, default: 0] += bucket.tokens
            turnsByDay[bucket.id, default: 0] += bucket.turns
        }
        windowTokens += agParsed.windowTokens
        windowTurns += agParsed.windowTurns
        todayTokens += agParsed.todayTokens
        todayTurns += agParsed.todayTurns
        todayInput += agParsed.todayBreakdown.inputTokens
        todayOutput += agParsed.todayBreakdown.outputTokens
        todayCacheRead += agParsed.todayBreakdown.cacheReadTokens
        if let agStart = agParsed.windowStart {
            if earliestIn5h == nil || agStart < earliestIn5h! { earliestIn5h = agStart }
        }
        lastSampled = maxDate(lastSampled, agParsed.lastSampledAt)
        for m in agParsed.topModels {
            modelCounts[m, default: 0] += 5
        }

        // 3. 检查最近 6 小时执行历史是否命中 Gemini 限额
        var activeLimit: UsageLimitInfo?
        let recentHistory = store.loadHistory()
        for rec in recentHistory where now.timeIntervalSince(rec.startedAt) <= 6 * 3600 {
            if let hit = rec.targetResults.first(where: { $0.provider == .geminiCLI && $0.hitUsageLimitAgain }) {
                let retryAt = rec.scheduledRetryAt ?? rec.finishedAt.addingTimeInterval(15 * 60)
                if retryAt > now {
                    activeLimit = UsageLimitInfo(
                        provider: .geminiCLI,
                        detectedAt: rec.finishedAt,
                        resetAt: retryAt,
                        rawMessage: hit.summary
                    )
                    break
                }
            }
        }

        let buckets = daySlots.map { slot in
            DailyUsageBucket(
                id: slot.key,
                date: slot.date,
                tokens: tokensByDay[slot.key] ?? 0,
                turns: turnsByDay[slot.key] ?? 0
            )
        }
        let installed = (status?.installed ?? registry.geminiCLI.isInstalled()) || agConvCount > 0

        return ProviderQuotaSnapshot(
            provider: .geminiCLI,
            installed: installed,
            source: activeLimit != nil ? .limitEventLog : .localLogEstimate,
            activeLimit: activeLimit,
            localWindowStart: earliestIn5h,
            localWindowEndsAt: earliestIn5h?.addingTimeInterval(5 * 3600),
            windowTokens: windowTokens,
            windowTurns: windowTurns,
            todayTokens: todayTokens,
            todayTurns: todayTurns,
            todayBreakdown: TokenBreakdown(
                inputTokens: todayInput,
                outputTokens: todayOutput,
                cacheReadTokens: todayCacheRead,
                cacheWriteTokens: 0
            ),
            dailyBuckets: buckets,
            topModels: modelCounts.sorted { $0.value > $1.value }.prefix(3).map(\.key),
            lastSampledAt: maxDate(lastSampled, activeLimit?.detectedAt),
            companionSourceName: agConvCount > 0 ? "Antigravity" : nil,
            companionTodayTurns: agParsed.todayTurns,
            companionTodayTokens: agParsed.todayTokens,
            companionConversationCount: agConvCount
        )
    }

    // MARK: - Helpers

    private static func readTailText(url: URL, maxBytes: Int) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        let end = (try? fh.seekToEnd()) ?? 0
        let offset = end > UInt64(maxBytes) ? end - UInt64(maxBytes) : 0
        try? fh.seek(toOffset: offset)
        let data = (try? fh.readToEnd()) ?? Data()
        return String(data: data, encoding: .utf8)
    }

    private static func last7DayKeys(now: Date, calendar: Calendar) -> [(key: String, date: Date)] {
        let startOfToday = calendar.startOfDay(for: now)
        let fmt = dayKeyFormatter()
        return (0..<7).reversed().compactMap { offset in
            guard let d = calendar.date(byAdding: .day, value: -offset, to: startOfToday) else { return nil }
            return (fmt.string(from: d), d)
        }
    }

    private static func dayKeyFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }

    private static func makeISOFormatter(fractional: Bool) -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = fractional
            ? [.withInternetDateTime, .withFractionalSeconds]
            : [.withInternetDateTime]
        return f
    }

    private static func intValue(_ any: Any?) -> Int {
        if let i = any as? Int { return i }
        if let n = any as? NSNumber { return n.intValue }
        return 0
    }

    private func maxDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case (let a?, let b?): return max(a, b)
        case (let a?, nil): return a
        case (nil, let b?): return b
        case (nil, nil): return nil
        }
    }
}
