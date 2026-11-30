import Foundation
import SQLite3

public final class CodexInspector: Sendable {
    public let paths: AppPaths

    public init(paths: AppPaths = .default) {
        self.paths = paths
    }

    public func isChatGPTDesktopRunning() -> Bool {
        for processName in ["ChatGPT", "Codex"] {
            let result = ShellRunner.run("/usr/bin/pgrep", arguments: ["-x", processName])
            if result.exitCode == 0 {
                return true
            }
        }
        return false
    }

    public func codexVersion() -> String? {
        guard let bin = AppPaths.resolveCodexBinary() else { return nil }
        let res = ShellRunner.run(bin, arguments: ["--version"])
        guard res.exitCode == 0 else { return nil }
        return res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 扫描 ~/.codex/thread-writer-locks 下正被活跃进程持有的线程 UUID 集合
    public func activeLockedThreadIds() -> Set<String> {
        let fm = FileManager.default
        let lockDir = paths.codexLocksDirectory
        guard let items = try? fm.contentsOfDirectory(at: lockDir, includingPropertiesForKeys: nil) else {
            return []
        }
        let lockFiles = items
            .filter { $0.pathExtension == "lock" && !$0.lastPathComponent.hasPrefix(".") }
            .map(\.path)
        guard !lockFiles.isEmpty else { return [] }

        let result = ShellRunner.run("/usr/sbin/lsof", arguments: ["-F", "n", "--"] + lockFiles)
        var locked = Set<String>()
        for line in result.stdout.split(separator: "\n") {
            guard line.hasPrefix("n") else { continue }
            let path = String(line.dropFirst())
            let url = URL(fileURLWithPath: path)
            if url.pathExtension == "lock" {
                let id = url.deletingPathExtension().lastPathComponent
                if !id.isEmpty && !id.hasPrefix(".") {
                    locked.insert(id)
                }
            }
        }
        return locked
    }

    /// 只读读取 ~/.codex/state_5.sqlite 的顶层交互式会话列表（自适应列 schema，兼容多版本 Codex）
    public func listThreads(limit: Int = 80) -> [CodexThread] {
        let dbPath = paths.codexStateDB.path
        guard FileManager.default.fileExists(atPath: dbPath) else { return [] }

        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)

        let columns = tableColumns(db: db, table: "threads")
        guard columns.contains("id"), columns.contains("cwd") else { return [] }

        let nameExpr: String
        if columns.contains("name") && columns.contains("title") {
            nameExpr = "COALESCE(NULLIF(trim(name), ''), substr(replace(title, char(10), ' '), 1, 80))"
        } else if columns.contains("title") {
            nameExpr = "substr(replace(title, char(10), ' '), 1, 80)"
        } else {
            nameExpr = "id"
        }

        let modelExpr = columns.contains("model") ? "COALESCE(model, '')" : "''"
        let effortExpr = columns.contains("reasoning_effort") ? "COALESCE(reasoning_effort, '')" : "''"
        let sortTsExpr = columns.contains("recency_at")
            ? "COALESCE(NULLIF(recency_at, 0), updated_at)"
            : "updated_at"
        let pinnedExpr = columns.contains("is_pinned") ? "COALESCE(is_pinned, 0)" : "0"

        var whereClauses = ["archived = 0"]
        if columns.contains("preview") {
            whereClauses.append("preview <> ''")
        }
        if columns.contains("attached_thread_parent_id") {
            whereClauses.append("attached_thread_parent_id IS NULL")
        }
        if columns.contains("source") {
            whereClauses.append("source IN ('cli', 'vscode', '{\"custom\":\"atlas\"}', '{\"custom\":\"chatgpt\"}')")
        }

        let sql = """
        SELECT id, \(nameExpr), cwd, \(modelExpr), \(effortExpr), \(sortTsExpr), \(pinnedExpr)
        FROM threads
        WHERE \(whereClauses.joined(separator: " AND "))
        ORDER BY \(pinnedExpr) DESC, \(sortTsExpr) DESC
        LIMIT ?;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))

        let lockedIds = activeLockedThreadIds()
        var results: [CodexThread] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = columnText(stmt, 0)
            let rawName = columnText(stmt, 1).trimmingCharacters(in: .whitespacesAndNewlines)
            let cwd = columnText(stmt, 2)
            let model = columnText(stmt, 3)
            let effort = columnText(stmt, 4)
            let ts = sqlite3_column_int64(stmt, 5)
            let pinned = sqlite3_column_int(stmt, 6) != 0

            guard !id.isEmpty else { continue }
            results.append(CodexThread(
                id: id,
                name: rawName.isEmpty ? id : rawName,
                cwd: cwd,
                model: model,
                reasoningEffort: effort.isEmpty ? "max" : effort,
                updatedAt: Date(timeIntervalSince1970: TimeInterval(ts)),
                isPinned: pinned,
                isLoadedInDesktop: lockedIds.contains(id)
            ))
        }
        return results
    }

    public func threadUpdatedAtMap(for threadIds: [String]) -> [String: Int64] {
        guard !threadIds.isEmpty else { return [:] }
        let dbPath = paths.codexStateDB.path
        guard FileManager.default.fileExists(atPath: dbPath) else { return [:] }

        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return [:]
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)

        let columns = tableColumns(db: db, table: "threads")
        let tsCol = columns.contains("updated_at_ms") ? "COALESCE(updated_at_ms, updated_at * 1000)" : "updated_at * 1000"
        let placeholders = Array(repeating: "?", count: threadIds.count).joined(separator: ",")
        let sql = "SELECT id, \(tsCol) FROM threads WHERE id IN (\(placeholders));"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [:] }
        defer { sqlite3_finalize(stmt) }

        for (idx, tid) in threadIds.enumerated() {
            sqlite3_bind_text(stmt, Int32(idx + 1), tid, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }

        var map: [String: Int64] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            map[columnText(stmt, 0)] = sqlite3_column_int64(stmt, 1)
        }
        return map
    }

    public func queuedItemCount(for threadIds: [String]) -> Int? {
        guard !threadIds.isEmpty else { return 0 }
        let dbPath = paths.codexQueueDB.path
        guard FileManager.default.fileExists(atPath: dbPath) else { return nil }

        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)

        let placeholders = Array(repeating: "?", count: threadIds.count).joined(separator: ",")
        let sql = "SELECT count(*) FROM queued_items WHERE thread_id IN (\(placeholders));"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }

        for (idx, tid) in threadIds.enumerated() {
            sqlite3_bind_text(stmt, Int32(idx + 1), tid, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }

        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int(stmt, 0))
        }
        return nil
    }

    public func totalThreadsCount() -> Int? {
        let dbPath = paths.codexStateDB.path
        guard FileManager.default.fileExists(atPath: dbPath) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT count(*) FROM threads;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int(stmt, 0))
        }
        return nil
    }

    /// 走 idx_logs_ts 索引只扫描最近 24 小时内的 codex_core::session::turn 日志，毫秒级识别最新限额重置时间
    public func detectLatestUsageLimit(lookbackHours: TimeInterval = 24) -> UsageLimitInfo? {
        let dbPath = paths.codexLogsDB.path
        guard FileManager.default.fileExists(atPath: dbPath) else { return nil }

        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)

        let cutoff = Int64(Date().addingTimeInterval(-lookbackHours * 3600).timeIntervalSince1970)
        let sql = """
        SELECT ts, feedback_log_body
        FROM logs
        WHERE ts >= ? AND target = 'codex_core::session::turn'
        ORDER BY ts DESC, id DESC
        LIMIT 120;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, cutoff)

        while sqlite3_step(stmt) == SQLITE_ROW {
            let ts = sqlite3_column_int64(stmt, 0)
            let body = columnText(stmt, 1)
            let lower = body.lowercased()
            guard lower.contains("usage limit") || body.contains("使用上限") || body.contains("速率限制") else {
                continue
            }
            let detectedDate = Date(timeIntervalSince1970: TimeInterval(ts))
            if let resetAt = Self.parseUsageLimitReset(from: body, referenceDate: detectedDate) {
                let snippet: String
                if let range = body.range(of: "Turn error:") {
                    snippet = String(body[range.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    snippet = String(body.suffix(220)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return UsageLimitInfo(detectedAt: detectedDate, resetAt: resetAt, rawMessage: snippet)
            }
        }
        return nil
    }

    /// 解析 Codex 限额错误文案中的精确重置时间（支持弯引号、英文完整日期、英文 12 小时制、中文 24 小时制、相对时长）
    public static func parseUsageLimitReset(
        from text: String,
        referenceDate: Date,
        calendar: Calendar = .current
    ) -> Date? {
        let normalized = text
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")

        // 1. 英文带日期：try again at Dec 1st, 2026 2:42 AM
        if let rawDateTime = firstCapture(
            pattern: #"try again at\s+([A-Za-z]{3,9}\s+\d{1,2}(?:st|nd|rd|th)?,?\s+\d{4}\s+\d{1,2}:\d{2}\s*[AP]M)"#,
            in: normalized,
            options: [.caseInsensitive]
        ) {
            let cleaned = rawDateTime.replacingOccurrences(
                of: #"(\d{1,2})(?:st|nd|rd|th)"#,
                with: "$1",
                options: .regularExpression
            ).replacingOccurrences(of: ",", with: "")
            let formats = ["MMM d yyyy h:mm a", "MMMM d yyyy h:mm a"]
            for fmt in formats {
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.timeZone = calendar.timeZone
                df.dateFormat = fmt
                if let parsed = df.date(from: cleaned) {
                    return parsed
                }
            }
        }

        // 2. 英文仅时间：try again at 7:44 AM
        if let rawTime = firstCapture(
            pattern: #"try again at\s+(\d{1,2}:\d{2}\s*[AP]M)"#,
            in: normalized,
            options: [.caseInsensitive]
        ) {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = calendar.timeZone
            df.dateFormat = "h:mm a"
            if let timeOnly = df.date(from: rawTime.uppercased()) {
                let tc = calendar.dateComponents([.hour, .minute], from: timeOnly)
                if let hour = tc.hour, let minute = tc.minute {
                    return resolveSameOrNextDay(hour: hour, minute: minute, referenceDate: referenceDate, calendar: calendar)
                }
            }
        }

        // 3. 中文 24 小时制：在 02:42后重试 / 将于 02:42 重置
        if let match = firstRegexMatch(
            pattern: #"(?:在|于)\s*(\d{1,2}):(\d{2})\s*(?:后重试|重置)"#,
            in: normalized
        ), match.count >= 3, let hour = Int(match[1]), let minute = Int(match[2]),
           (0...23).contains(hour), (0...59).contains(minute) {
            return resolveSameOrNextDay(hour: hour, minute: minute, referenceDate: referenceDate, calendar: calendar)
        }

        // 4. 相对时长：try again in X days Y hours Z minutes
        if let relMatch = firstRegexMatch(
            pattern: #"try again in\s+(?:(\d+)\s*days?\s*)?(?:(\d+)\s*hours?\s*)?(?:(\d+)\s*minutes?)?"#,
            in: normalized,
            options: [.caseInsensitive]
        ) {
            let days = relMatch.count > 1 ? (Int(relMatch[1]) ?? 0) : 0
            let hours = relMatch.count > 2 ? (Int(relMatch[2]) ?? 0) : 0
            let mins = relMatch.count > 3 ? (Int(relMatch[3]) ?? 0) : 0
            let totalSec = TimeInterval(days * 86400 + hours * 3600 + mins * 60)
            if totalSec > 0 {
                return referenceDate.addingTimeInterval(totalSec)
            }
        }

        return nil
    }

    private static func resolveSameOrNextDay(
        hour: Int,
        minute: Int,
        referenceDate: Date,
        calendar: Calendar
    ) -> Date? {
        var comps = calendar.dateComponents([.year, .month, .day], from: referenceDate)
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        guard var candidate = calendar.date(from: comps) else { return nil }
        if candidate <= referenceDate.addingTimeInterval(-60) {
            candidate = calendar.date(byAdding: .day, value: 1, to: candidate) ?? candidate
        }
        return candidate
    }

    private static func firstCapture(
        pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> String? {
        guard let groups = firstRegexMatch(pattern: pattern, in: text, options: options),
              groups.count > 1, !groups[1].isEmpty else {
            return nil
        }
        return groups[1]
    }

    private static func firstRegexMatch(
        pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: nsRange) else {
            return nil
        }
        var results: [String] = []
        for idx in 0..<match.numberOfRanges {
            let r = match.range(at: idx)
            if r.location != NSNotFound, let swiftRange = Range(r, in: text) {
                results.append(String(text[swiftRange]))
            } else {
                results.append("")
            }
        }
        return results
    }

    private func tableColumns(db: OpaquePointer, table: String) -> Set<String> {
        var cols = Set<String>()
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return cols
        }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            cols.insert(columnText(stmt, 1))
        }
        return cols
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: ptr)
    }
}

public struct ShellResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
}

public enum ShellRunner {
    @discardableResult
    public static func run(
        _ executablePath: String,
        arguments: [String] = [],
        currentDirectoryURL: URL? = nil,
        environment: [String: String]? = nil
    ) -> ShellResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        if let currentDirectoryURL {
            proc.currentDirectoryURL = currentDirectoryURL
        }
        if let environment {
            proc.environment = environment
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        var stdoutData = Data()
        var stderrData = Data()
        let readGroup = DispatchGroup()

        do {
            try proc.run()
        } catch {
            return ShellResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutData = outPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrData = errPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        proc.waitUntilExit()
        readGroup.wait()

        return ShellResult(
            exitCode: proc.terminationStatus,
            stdout: String(data: stdoutData, encoding: .utf8) ?? "",
            stderr: String(data: stderrData, encoding: .utf8) ?? ""
        )
    }
}
