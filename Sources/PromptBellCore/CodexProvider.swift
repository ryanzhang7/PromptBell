import Foundation
import Darwin
import SQLite3

public final class CodexProvider: AgentProvider, Sendable {
    public let paths: AppPaths

    public init(paths: AppPaths = .default) {
        self.paths = paths
    }

    public var id: ProviderID { .codex }

    public var capabilities: ProviderCapabilities {
        ProviderCapabilities(
            supportsLiveDesktopQueue: true,
            supportsSessionResume: true,
            supportsNewTask: true,
            supportsLimitDetection: true,
            supportsDesktopDeepLink: true
        )
    }

    public func binaryPath() -> String? {
        AppPaths.resolveCodexBinary()
    }

    public func version() -> String? {
        guard let bin = binaryPath() else { return nil }
        let res = ShellRunner.run(bin, arguments: ["--version"], timeoutSeconds: 5)
        guard res.exitCode == 0 else { return nil }
        return res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func isDesktopRunning() -> Bool {
        for processName in ["ChatGPT", "Codex"] {
            if ShellRunner.run("/usr/bin/pgrep", arguments: ["-x", processName], timeoutSeconds: 3).exitCode == 0 {
                return true
            }
        }
        return false
    }

    /// 检查桌面端内置 codex app-server 引擎是否已经就绪
    public func isAppServerRunning() -> Bool {
        ShellRunner.run("/usr/bin/pgrep", arguments: ["-f", "codex.*app-server"], timeoutSeconds: 3).exitCode == 0
    }

    /// 从 Electron SingletonLock 符号链接目标（格式 `<hostname>-<pid>`）提取 PID
    public static func parseSingletonLockPID(from linkDestination: String) -> Int32? {
        guard let lastDash = linkDestination.lastIndex(of: "-") else { return nil }
        let suffix = linkDestination[linkDestination.index(after: lastDash)...]
        guard !suffix.isEmpty, let pid = Int32(suffix), pid > 0 else { return nil }
        return pid
    }

    public static func isProcessAlive(pid: Int32) -> Bool {
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// 仅当确认 SingletonLock 指向的 PID 已死且桌面端未运行时，清理陈旧 Electron 单例死锁文件
    @discardableResult
    public static func cleanupStaleSingletonLocksIfDead(
        in supportDirectory: URL,
        processAliveCheck: (Int32) -> Bool = isProcessAlive(pid:)
    ) -> Bool {
        let fm = FileManager.default
        let lockURL = supportDirectory.appendingPathComponent("SingletonLock")
        guard let destination = try? fm.destinationOfSymbolicLink(atPath: lockURL.path) else {
            return false
        }
        guard let pid = parseSingletonLockPID(from: destination) else {
            return false
        }
        // 只要对应进程仍然存活，绝不触碰锁文件
        guard !processAliveCheck(pid) else {
            return false
        }
        for name in ["SingletonLock", "SingletonCookie", "SingletonSocket"] {
            let item = supportDirectory.appendingPathComponent(name)
            try? fm.removeItem(at: item)
        }
        return true
    }

    public struct DesktopPreparationResult: Equatable, Sendable {
        public let desktopRunning: Bool
        public let appServerReady: Bool
        public let launchedApp: Bool
        public let cleanedStaleLocks: Bool
        public let activatedThreadIds: Set<String>
        public let elapsedSeconds: Int
    }

    /// 若 Codex 桌面端未运行则自动拉起并等待就绪，随后依次激活目标会话窗口，确保 queue 投递后能在桌面界面实时看到执行
    public func ensureDesktopReadyAndActivateSessions(
        threadIds: [String],
        maxLaunchWaitSeconds: Int = 60,
        maxActivateWaitSeconds: Int = 14,
        logHandler: ((String) -> Void)? = nil
    ) -> DesktopPreparationResult {
        let uniqueIds = Array(Set(threadIds.filter { !$0.isEmpty }))
        let start = Date()
        var launchedApp = false
        var cleanedStaleLocks = false
        var running = isDesktopRunning()
        var appServerReady = running && (isAppServerRunning() || !activeLockedThreadIds().isEmpty)

        if !running {
            cleanedStaleLocks = Self.cleanupStaleSingletonLocksIfDead(in: paths.codexDesktopAppSupportDirectory)
            if cleanedStaleLocks {
                logHandler?("检测到上次异常退出残留的 Codex 单例死锁文件（进程已退出），已自动清理。")
            }

            if let appPath = AppPaths.resolveCodexDesktopAppPath() {
                logHandler?("Codex 桌面端未运行，正在自动拉起：\(appPath)…")
                let res = ShellRunner.run("/usr/bin/open", arguments: ["-a", appPath], timeoutSeconds: 10)
                launchedApp = (res.exitCode == 0)
                if !launchedApp {
                    logHandler?("拉起桌面端失败（RC=\(res.exitCode)）：\(res.combinedOutput)")
                }
            } else {
                logHandler?("未找到 Codex / ChatGPT 桌面应用，将直接按后续投递策略处理。")
            }

            if launchedApp {
                let deadline = Date().addingTimeInterval(TimeInterval(maxLaunchWaitSeconds))
                while Date() < deadline {
                    Thread.sleep(forTimeInterval: 2.0)
                    running = isDesktopRunning()
                    if running {
                        let hasServer = isAppServerRunning()
                        let lockedNow = activeLockedThreadIds()
                        if hasServer || !lockedNow.isEmpty {
                            appServerReady = true
                            logHandler?("Codex 桌面端已就绪（耗时 \(Int(Date().timeIntervalSince(start))) 秒，活跃写锁 \(lockedNow.count) 个），缓冲 3 秒后激活目标窗口…")
                            Thread.sleep(forTimeInterval: 3.0)
                            break
                        }
                    }
                }
                if !appServerReady {
                    running = isDesktopRunning()
                    logHandler?("等待 Codex 桌面端初始化达到上限（\(maxLaunchWaitSeconds) 秒，desktopRunning=\(running)），继续后续流程。")
                }
            }
        } else {
            logHandler?("Codex 桌面端已在运行中，检查目标会话窗口激活状态…")
        }

        // 若桌面端正在运行，检查目标会话是否已加载；对未加载会话依次用深链接激活
        var currentLocked = activeLockedThreadIds()
        if running && !uniqueIds.isEmpty {
            let missing = uniqueIds.filter { !currentLocked.contains($0) }
            if !missing.isEmpty {
                logHandler?("发现 \(missing.count) 个目标窗口尚未在桌面端加载，正在逐个深链接激活…")
                for (idx, tid) in missing.enumerated() {
                    _ = openSessionInDesktop(sessionId: tid)
                    if idx + 1 < missing.count {
                        Thread.sleep(forTimeInterval: 1.5)
                    }
                }

                let activateDeadline = Date().addingTimeInterval(TimeInterval(maxActivateWaitSeconds))
                while Date() < activateDeadline {
                    Thread.sleep(forTimeInterval: 1.5)
                    currentLocked = activeLockedThreadIds()
                    if missing.allSatisfy({ currentLocked.contains($0) }) {
                        logHandler?("全部 \(missing.count) 个目标窗口已成功在桌面端激活就绪。")
                        break
                    }
                }
            } else {
                logHandler?("全部 \(uniqueIds.count) 个目标窗口均已在桌面端活跃加载。")
            }
        }

        return DesktopPreparationResult(
            desktopRunning: running,
            appServerReady: appServerReady,
            launchedApp: launchedApp,
            cleanedStaleLocks: cleanedStaleLocks,
            activatedThreadIds: currentLocked.intersection(uniqueIds),
            elapsedSeconds: Int(Date().timeIntervalSince(start))
        )
    }

    /// 仅切窗激活该会话在 ChatGPT/Codex 桌面端中的写锁，不模拟任何键盘输入
    public func openSessionInDesktop(sessionId: String) -> Bool {
        guard !sessionId.isEmpty else { return false }
        let res = ShellRunner.run("/usr/bin/open", arguments: ["codex://threads/\(sessionId)"], timeoutSeconds: 5)
        return res.exitCode == 0
    }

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

        let result = ShellRunner.run("/usr/sbin/lsof", arguments: ["-F", "n", "--"] + lockFiles, timeoutSeconds: 5)
        var locked = Set<String>()
        for line in result.stdout.split(separator: "\n") {
            guard line.hasPrefix("n") else { continue }
            let url = URL(fileURLWithPath: String(line.dropFirst()))
            if url.pathExtension == "lock" {
                let tid = url.deletingPathExtension().lastPathComponent
                if !tid.isEmpty && !tid.hasPrefix(".") {
                    locked.insert(tid)
                }
            }
        }
        return locked
    }

    public func listSessions(limit: Int = 60) -> [AgentSession] {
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
        let tokensExpr = columns.contains("tokens_used") ? "COALESCE(tokens_used, 0)" : "0"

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
        SELECT id, \(nameExpr), cwd, \(modelExpr), \(effortExpr), \(sortTsExpr), \(pinnedExpr), \(tokensExpr)
        FROM threads
        WHERE \(whereClauses.joined(separator: " AND "))
        ORDER BY \(pinnedExpr) DESC, \(sortTsExpr) DESC
        LIMIT ?;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))

        let lockedIds = activeLockedThreadIds()
        var results: [AgentSession] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let tid = columnText(stmt, 0)
            let rawName = columnText(stmt, 1).trimmingCharacters(in: .whitespacesAndNewlines)
            let cwd = columnText(stmt, 2)
            let model = columnText(stmt, 3)
            let effort = columnText(stmt, 4)
            let ts = sqlite3_column_int64(stmt, 5)
            let pinned = sqlite3_column_int(stmt, 6) != 0
            let tokens = Int(sqlite3_column_int64(stmt, 7))

            guard !tid.isEmpty else { continue }
            results.append(AgentSession(
                provider: .codex,
                sessionId: tid,
                name: rawName.isEmpty ? tid : rawName,
                cwd: cwd,
                model: model,
                reasoningEffort: effort.isEmpty ? "max" : effort,
                updatedAt: Date(timeIntervalSince1970: TimeInterval(ts)),
                isPinned: pinned,
                isLoadedInDesktop: lockedIds.contains(tid),
                estimatedTokens: tokens > 0 ? tokens : nil
            ))
        }
        return results
    }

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
            guard UsageLimitParser.looksLikeUsageLimitError(body) else { continue }
            let detectedDate = Date(timeIntervalSince1970: TimeInterval(ts))
            if let resetAt = UsageLimitParser.parseResetDate(from: body, referenceDate: detectedDate) {
                let snippet: String
                if let range = body.range(of: "Turn error:") {
                    snippet = String(body[range.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    snippet = String(body.suffix(220)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return UsageLimitInfo(provider: .codex, detectedAt: detectedDate, resetAt: resetAt, rawMessage: snippet)
            }
        }
        return nil
    }

    /// 检查某几个 thread 在指定起始时间之后是否在 logs_2.sqlite 中再次出现 usage limit 报错
    public func threadsHitLimitSince(threadIds: [String], sinceEpochSeconds: Int64) -> Set<String> {
        guard !threadIds.isEmpty else { return [] }
        let dbPath = paths.codexLogsDB.path
        guard FileManager.default.fileExists(atPath: dbPath) else { return [] }

        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)

        let placeholders = Array(repeating: "?", count: threadIds.count).joined(separator: ",")
        let sql = """
        SELECT thread_id, feedback_log_body
        FROM logs
        WHERE ts >= ? AND target = 'codex_core::session::turn' AND thread_id IN (\(placeholders))
        ORDER BY id DESC
        LIMIT 60;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, sinceEpochSeconds)
        for (idx, tid) in threadIds.enumerated() {
            sqlite3_bind_text(stmt, Int32(idx + 2), tid, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }

        var hit = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            let tid = columnText(stmt, 0)
            let body = columnText(stmt, 1)
            if UsageLimitParser.looksLikeUsageLimitError(body) {
                hit.insert(tid)
            }
        }
        return hit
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

    public func deliver(_ context: DeliveryContext) -> ProviderDeliveryOutcome {
        let target = context.target
        guard let codexBin = binaryPath() else {
            let msg = "未找到 Codex CLI 可执行文件"
            try? msg.write(to: context.logFileURL, atomically: true, encoding: .utf8)
            return ProviderDeliveryOutcome(result: TargetRunResult(
                provider: .codex,
                threadId: target.threadId,
                threadName: target.threadName,
                method: "missing-binary",
                exitCode: -1,
                consumedConfirmed: false,
                logPath: context.logFileURL.path,
                summary: msg
            ))
        }

        let cwdURL = FileManager.default.fileExists(atPath: target.cwd)
            ? URL(fileURLWithPath: target.cwd, isDirectory: true)
            : FileManager.default.homeDirectoryForCurrentUser
        let hasGit = FileManager.default.fileExists(atPath: cwdURL.appendingPathComponent(".git").path)
        let effort = target.reasoningEffort.isEmpty ? "max" : target.reasoningEffort

        // 新建空白任务：直接 codex exec
        if target.kind == .newTask {
            var args = ["exec", "--dangerously-bypass-approvals-and-sandbox"]
            if !hasGit { args.append("--skip-git-repo-check") }
            args += ["-c", "model_reasoning_effort=\"\(effort)\"", context.prompt]
            let res = ShellRunner.run(codexBin, arguments: args, currentDirectoryURL: cwdURL, environment: context.environment)
            let output = res.combinedOutput
            try? output.write(to: context.logFileURL, atomically: true, encoding: .utf8)
            let hitLimit = UsageLimitParser.looksLikeUsageLimitError(output)
            return ProviderDeliveryOutcome(result: TargetRunResult(
                provider: .codex,
                threadId: "new-task",
                threadName: target.threadName,
                method: "codex-exec",
                exitCode: hitLimit ? 42 : res.exitCode,
                consumedConfirmed: res.exitCode == 0 && !hitLimit,
                hitUsageLimitAgain: hitLimit,
                logPath: context.logFileURL.path,
                summary: hitLimit ? "命中限额限制，准备退避重试" : (res.exitCode == 0 ? "Codex 新任务执行完成" : "Codex 执行失败 (RC=\(res.exitCode))")
            ))
        }

        let desktopRunning = isDesktopRunning()
        let lockedIds = activeLockedThreadIds()
        let isLocked = lockedIds.contains(target.threadId)

        let shouldUseQueue: Bool
        switch context.task.deliveryMode {
        case .queueOnly:
            shouldUseQueue = true
        case .cliResumeOnly:
            shouldUseQueue = false
        case .queuePreferredWithFallback:
            shouldUseQueue = desktopRunning
        }

        if shouldUseQueue {
            var args = ["queue", "--thread", target.threadId, "--message", context.prompt]
            if !isLocked && !desktopRunning {
                args.append("--resume")
            }
            let res = ShellRunner.run(codexBin, arguments: args, environment: context.environment, timeoutSeconds: 30)
            let combined = res.combinedOutput
            try? combined.write(to: context.logFileURL, atomically: true, encoding: .utf8)
            let firstLine = combined.split(separator: "\n").first.map(String.init) ?? (res.exitCode == 0 ? "已入队" : "入队失败")
            return ProviderDeliveryOutcome(
                result: TargetRunResult(
                    provider: .codex,
                    threadId: target.threadId,
                    threadName: target.threadName,
                    method: "queue",
                    exitCode: res.exitCode,
                    consumedConfirmed: false,
                    logPath: context.logFileURL.path,
                    summary: firstLine
                ),
                usedCLIFallback: false,
                needsQueueVerification: res.exitCode == 0
            )
        } else {
            if isLocked {
                let msg = "目标会话被桌面端持有写锁，无法执行 CLI exec resume"
                try? msg.write(to: context.logFileURL, atomically: true, encoding: .utf8)
                return ProviderDeliveryOutcome(result: TargetRunResult(
                    provider: .codex,
                    threadId: target.threadId,
                    threadName: target.threadName,
                    method: "exec-resume",
                    exitCode: -2,
                    consumedConfirmed: false,
                    logPath: context.logFileURL.path,
                    summary: msg
                ))
            }

            var args = ["exec", "resume", "--all", "--dangerously-bypass-approvals-and-sandbox"]
            if !hasGit { args.append("--skip-git-repo-check") }
            args += ["-c", "model_reasoning_effort=\"\(effort)\"", target.threadId, context.prompt]

            let res = ShellRunner.run(codexBin, arguments: args, currentDirectoryURL: cwdURL, environment: context.environment)
            let combined = res.combinedOutput
            try? combined.write(to: context.logFileURL, atomically: true, encoding: .utf8)
            let hitLimit = UsageLimitParser.looksLikeUsageLimitError(combined)
            return ProviderDeliveryOutcome(
                result: TargetRunResult(
                    provider: .codex,
                    threadId: target.threadId,
                    threadName: target.threadName,
                    method: "exec-resume",
                    exitCode: hitLimit ? 42 : res.exitCode,
                    consumedConfirmed: res.exitCode == 0 && !hitLimit,
                    hitUsageLimitAgain: hitLimit,
                    logPath: context.logFileURL.path,
                    summary: hitLimit ? "命中限额限制，准备退避重试" : (res.exitCode == 0 ? "CLI 原会话续跑完成" : "CLI 续跑失败 (RC=\(res.exitCode))")
                ),
                usedCLIFallback: true,
                needsQueueVerification: false
            )
        }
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
