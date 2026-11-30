import Foundation

public final class TaskExecutor: Sendable {
    public let paths: AppPaths
    public let store: TaskStore
    public let inspector: CodexInspector
    public let launchd: LaunchdManager

    public init(paths: AppPaths = .default) {
        self.paths = paths
        self.store = TaskStore(paths: paths)
        self.inspector = CodexInspector(paths: paths)
        self.launchd = LaunchdManager(paths: paths)
    }

    public func execute(taskId: UUID, triggeredManually: Bool = false) throws -> RunRecord {
        try paths.ensureDirectories()
        guard let task = store.task(withId: taskId) else {
            throw NSError(
                domain: "TaskExecutor",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "未找到任务 ID: \(taskId.uuidString)"]
            )
        }

        let sleepGuard = SleepPreventor()
        sleepGuard.acquire(reason: "CodexScheduler 正在执行定时任务 \(task.title)")
        defer { sleepGuard.release() }

        let runId = UUID()
        let startedAt = Date()
        let tsTag = Self.fileTimestamp(startedAt)
        let mainLogURL = paths.logsDirectory.appendingPathComponent("run_\(task.shortId)_\(tsTag).log")
        var logLines: [String] = []

        func appendLog(_ message: String) {
            let line = "[\(Self.logTimestamp(Date()))] \(message)"
            logLines.append(line)
            try? (logLines.joined(separator: "\n") + "\n").write(to: mainLogURL, atomically: true, encoding: .utf8)
        }

        appendLog("开始执行任务「\(task.title)」(id=\(task.id.uuidString), manual=\(triggeredManually), mode=\(task.deliveryMode.rawValue), order=\(task.dispatchOrder.displayText))")

        guard let codexBin = AppPaths.resolveCodexBinary() else {
            appendLog("错误：未找到可用的 Codex CLI 可执行文件。")
            let record = RunRecord(
                id: runId,
                taskId: task.id,
                taskTitle: task.title,
                startedAt: startedAt,
                finishedAt: Date(),
                overallSuccess: false,
                logPath: mainLogURL.path,
                targetResults: []
            )
            try? store.appendHistory(record)
            sendNotification(title: "CodexScheduler 执行失败", body: "「\(task.title)」未找到 Codex CLI")
            return record
        }

        appendLog("使用 Codex CLI：\(codexBin)")
        let env = AppPaths.buildExecutionEnvironment()
        let desktopRunning = inspector.isChatGPTDesktopRunning()
        let lockedIds = inspector.activeLockedThreadIds()
        appendLog("桌面端状态：\(desktopRunning ? "运行中" : "未运行")，当前活跃持锁窗口数：\(lockedIds.count)")

        let beforeUpdatedMap = inspector.threadUpdatedAtMap(for: task.targets.map(\.threadId))

        var usedFallback = false
        let results: [TargetRunResult]

        switch task.dispatchOrder {
        case .parallel:
            let resultsLock = NSLock()
            var indexedResults = [Int: TargetRunResult]()
            let group = DispatchGroup()

            for (idx, target) in task.targets.enumerated() {
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let (res, fallbackHit) = self.dispatchSingleTarget(
                        task: task,
                        target: target,
                        runTag: tsTag,
                        codexBin: codexBin,
                        env: env,
                        desktopRunning: desktopRunning,
                        lockedIds: lockedIds
                    )
                    resultsLock.lock()
                    indexedResults[idx] = res
                    if fallbackHit { usedFallback = true }
                    resultsLock.unlock()
                    group.leave()
                }
            }
            group.wait()
            results = (0..<task.targets.count).compactMap { indexedResults[$0] }

        case .serial(let delaySeconds):
            var list: [TargetRunResult] = []
            for (idx, target) in task.targets.enumerated() {
                let (res, fallbackHit) = dispatchSingleTarget(
                    task: task,
                    target: target,
                    runTag: tsTag,
                    codexBin: codexBin,
                    env: env,
                    desktopRunning: desktopRunning,
                    lockedIds: lockedIds
                )
                if fallbackHit { usedFallback = true }
                list.append(res)
                if idx + 1 < task.targets.count && delaySeconds > 0 {
                    appendLog("串行等待 \(delaySeconds) 秒后发送下一个窗口…")
                    Thread.sleep(forTimeInterval: TimeInterval(delaySeconds))
                }
            }
            results = list
        }

        // 若有走 queue 成功的窗口，等待 8 秒后只读复查队列残留与 updated_at 推进情况
        let queuedThreadIds = results.filter { $0.method == "queue" && $0.exitCode == 0 }.map(\.threadId)
        var verifiedResults = results
        if !queuedThreadIds.isEmpty {
            appendLog("已通过 codex queue 发送 \(queuedThreadIds.count) 个窗口，等待 8 秒复核桌面端消费状态…")
            Thread.sleep(forTimeInterval: 8)
            let remaining = inspector.queuedItemCount(for: queuedThreadIds)
            let afterUpdatedMap = inspector.threadUpdatedAtMap(for: queuedThreadIds)
            appendLog("8 秒后目标队列残留数：\(remaining.map(String.init) ?? "未知")")

            for i in verifiedResults.indices {
                guard verifiedResults[i].method == "queue" && verifiedResults[i].exitCode == 0 else { continue }
                let tid = verifiedResults[i].threadId
                let beforeTs = beforeUpdatedMap[tid] ?? 0
                let afterTs = afterUpdatedMap[tid] ?? 0
                let updatedAdvanced = afterTs > beforeTs
                let queueEmpty = (remaining == 0)
                verifiedResults[i].consumedConfirmed = queueEmpty || updatedAdvanced
                if queueEmpty && updatedAdvanced {
                    verifiedResults[i].summary = "已入队并确认被桌面端消费执行"
                } else if queueEmpty {
                    verifiedResults[i].summary = "队列已消费清空"
                } else if updatedAdvanced {
                    verifiedResults[i].summary = "会话已更新"
                } else {
                    verifiedResults[i].summary = "已入队（8 秒内未确认消费，可能该窗口未在桌面端加载）"
                }
            }
        }

        for r in verifiedResults {
            appendLog("目标「\(r.threadName)」(\(r.threadId)): method=\(r.method), rc=\(r.exitCode), confirmed=\(r.consumedConfirmed), summary=\(r.summary)")
        }

        if usedFallback && task.reopenChatGPTAfterFallback {
            appendLog("兜底 CLI 续跑完成，尝试重新打开 ChatGPT 桌面端…")
            _ = ShellRunner.run("/usr/bin/open", arguments: ["-a", "/Applications/ChatGPT.app"])
        }

        let overallSuccess = !verifiedResults.isEmpty && verifiedResults.allSatisfy { $0.exitCode == 0 }
        let finishedAt = Date()
        appendLog("任务执行结束：overallSuccess=\(overallSuccess)")

        let record = RunRecord(
            id: runId,
            taskId: task.id,
            taskTitle: task.title,
            startedAt: startedAt,
            finishedAt: finishedAt,
            overallSuccess: overallSuccess,
            logPath: mainLogURL.path,
            targetResults: verifiedResults
        )
        try? store.appendHistory(record)

        // 更新任务状态（单次定时自动停用并清理 launchd plist）
        var allTasks = store.loadTasks()
        if let idx = allTasks.firstIndex(where: { $0.id == task.id }) {
            allTasks[idx].lastRunAt = finishedAt
            if allTasks[idx].isOnce && !triggeredManually {
                allTasks[idx].enabled = false
            }
            try? store.saveTasks(allTasks)
        }

        if task.isOnce && !triggeredManually {
            appendLog("一次性任务已完成，自动清理 LaunchAgent：\(task.launchdLabel)")
            launchd.cleanupOnceTaskAgentAsync(label: task.launchdLabel)
        }

        let successCount = verifiedResults.filter { $0.exitCode == 0 }.count
        let notifTitle = overallSuccess ? "CodexScheduler 已发送" : "CodexScheduler 部分失败"
        let notifBody = "「\(task.title)」成功 \(successCount)/\(verifiedResults.count) 个窗口"
        sendNotification(title: notifTitle, body: notifBody)

        return record
    }

    private func dispatchSingleTarget(
        task: ScheduledTask,
        target: TaskTarget,
        runTag: String,
        codexBin: String,
        env: [String: String],
        desktopRunning: Bool,
        lockedIds: Set<String>
    ) -> (TargetRunResult, Bool) {
        let shortTarget = String(target.threadId.prefix(8))
        let targetLogURL = paths.logsDirectory.appendingPathComponent("run_\(task.shortId)_\(runTag)_\(shortTarget).log")

        guard let prompt = store.loadPrompt(fileName: target.promptFileName),
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let msg = "提示词文件缺失或为空：\(target.promptFileName)"
            try? msg.write(to: targetLogURL, atomically: true, encoding: .utf8)
            return (TargetRunResult(
                threadId: target.threadId,
                threadName: target.threadName,
                method: "skipped",
                exitCode: -1,
                consumedConfirmed: false,
                logPath: targetLogURL.path,
                summary: msg
            ), false)
        }

        let isLocked = lockedIds.contains(target.threadId)
        let shouldUseQueue: Bool
        switch task.deliveryMode {
        case .queueOnly:
            shouldUseQueue = true
        case .cliResumeOnly:
            shouldUseQueue = false
        case .queuePreferredWithFallback:
            shouldUseQueue = desktopRunning
        }

        if shouldUseQueue {
            var args = ["queue", "--thread", target.threadId, "--message", prompt]
            if !isLocked && !desktopRunning {
                args.append("--resume")
            }
            let res = ShellRunner.run(codexBin, arguments: args, environment: env)
            let combined = [res.stdout, res.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
            try? combined.write(to: targetLogURL, atomically: true, encoding: .utf8)
            let firstLine = combined.split(separator: "\n").first.map(String.init) ?? (res.exitCode == 0 ? "已入队" : "入队失败")
            return (TargetRunResult(
                threadId: target.threadId,
                threadName: target.threadName,
                method: "queue",
                exitCode: res.exitCode,
                consumedConfirmed: false,
                logPath: targetLogURL.path,
                summary: firstLine
            ), false)
        } else {
            // CLI 原会话续跑（要求无活跃写锁）
            if isLocked {
                let msg = "目标会话当前被桌面端持有写锁，无法使用 CLI exec resume（请改用桌面端队列模式或先关闭桌面端）。"
                try? msg.write(to: targetLogURL, atomically: true, encoding: .utf8)
                return (TargetRunResult(
                    threadId: target.threadId,
                    threadName: target.threadName,
                    method: "exec-resume",
                    exitCode: -2,
                    consumedConfirmed: false,
                    logPath: targetLogURL.path,
                    summary: msg
                ), false)
            }

            let cwdURL = FileManager.default.fileExists(atPath: target.cwd)
                ? URL(fileURLWithPath: target.cwd, isDirectory: true)
                : FileManager.default.homeDirectoryForCurrentUser
            let hasGit = FileManager.default.fileExists(atPath: cwdURL.appendingPathComponent(".git").path)

            var args = ["exec", "resume", "--all", "--dangerously-bypass-approvals-and-sandbox"]
            if !hasGit {
                args.append("--skip-git-repo-check")
            }
            let effort = target.reasoningEffort.isEmpty ? "max" : target.reasoningEffort
            args += ["-c", "model_reasoning_effort=\"\(effort)\"", target.threadId, prompt]

            let res = ShellRunner.run(codexBin, arguments: args, currentDirectoryURL: cwdURL, environment: env)
            let combined = [res.stdout, res.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
            try? combined.write(to: targetLogURL, atomically: true, encoding: .utf8)
            return (TargetRunResult(
                threadId: target.threadId,
                threadName: target.threadName,
                method: "exec-resume",
                exitCode: res.exitCode,
                consumedConfirmed: res.exitCode == 0,
                logPath: targetLogURL.path,
                summary: res.exitCode == 0 ? "CLI 原会话续跑完成" : "CLI 续跑退出码 \(res.exitCode)"
            ), true)
        }
    }

    private func sendNotification(title: String, body: String) {
        let safeTitle = title.replacingOccurrences(of: "\"", with: "\\\"")
        let safeBody = body.replacingOccurrences(of: "\"", with: "\\\"")
        let script = "display notification \"\(safeBody)\" with title \"\(safeTitle)\""
        _ = ShellRunner.run("/usr/bin/osascript", arguments: ["-e", script])
    }

    private static func logTimestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return f.string(from: date)
    }

    private static func fileTimestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f.string(from: date)
    }
}
