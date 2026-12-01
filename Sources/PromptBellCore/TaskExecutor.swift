import Foundation

public final class TaskExecutor: Sendable {
    public let paths: AppPaths
    public let store: TaskStore
    public let registry: ProviderRegistry
    public let launchd: LaunchdManager

    public init(paths: AppPaths = .default) {
        self.paths = paths
        self.store = TaskStore(paths: paths)
        self.registry = ProviderRegistry(paths: paths)
        self.launchd = LaunchdManager(paths: paths)
    }

    public func execute(
        taskId: UUID,
        triggeredManually: Bool = false,
        retryAttempt: Int = 0
    ) throws -> RunRecord {
        try paths.ensureDirectories()
        guard let task = store.task(withId: taskId) else {
            throw NSError(
                domain: "TaskExecutor",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "未找到任务 ID: \(taskId.uuidString)"]
            )
        }

        let sleepGuard = SleepPreventor()
        sleepGuard.acquire(reason: "PromptBell 正在执行定时任务 \(task.title)")
        defer { sleepGuard.release() }

        let runId = UUID()
        let startedAt = Date()
        let startEpoch = Int64(startedAt.timeIntervalSince1970)
        let tsTag = Self.fileTimestamp(startedAt)
        let mainLogURL = paths.logsDirectory.appendingPathComponent("run_\(task.shortId)_\(tsTag).log")
        var logLines: [String] = []

        func appendLog(_ message: String) {
            let line = "[\(Self.logTimestamp(Date()))] \(message)"
            logLines.append(line)
            try? (logLines.joined(separator: "\n") + "\n").write(to: mainLogURL, atomically: true, encoding: .utf8)
        }

        appendLog("开始执行任务「\(task.title)」(id=\(task.id.uuidString), manual=\(triggeredManually), retryAttempt=\(retryAttempt), targets=\(task.targets.count))")

        // 睡眠错过补发窗口校验（仅对非手动、首次触发的单次任务生效）
        if !triggeredManually, retryAttempt == 0,
           case .once(let scheduledDate) = task.schedule,
           task.catchUpWindowMinutes > 0 {
            let lateSeconds = startedAt.timeIntervalSince(scheduledDate)
            if lateSeconds > TimeInterval(task.catchUpWindowMinutes * 60) {
                let lateMin = Int(lateSeconds / 60)
                appendLog("跳过执行：原定触发时间已超过允许的补发窗口（延迟 \(lateMin) 分钟 > 上限 \(task.catchUpWindowMinutes) 分钟），防止误发旧指令。")
                let record = RunRecord(
                    id: runId,
                    taskId: task.id,
                    taskTitle: task.title,
                    startedAt: startedAt,
                    finishedAt: Date(),
                    overallSuccess: false,
                    retryAttempt: retryAttempt,
                    logPath: mainLogURL.path,
                    targetResults: [
                        TargetRunResult(
                            provider: task.targets.first?.provider ?? .codex,
                            threadId: "-",
                            threadName: task.title,
                            method: "missed-window",
                            exitCode: -3,
                            consumedConfirmed: false,
                            logPath: mainLogURL.path,
                            summary: "因休眠延迟 \(lateMin) 分钟，超过补发窗口（\(task.catchUpWindowMinutes) 分钟）已跳过"
                        )
                    ]
                )
                try? store.appendHistory(record)
                markOnceTaskCompletedIfNeeded(task: task, finishedAt: Date(), triggeredManually: false)
                launchd.cleanupOnceTaskAgentAsync(label: task.launchdLabel)
                sendNotification(title: "PromptBell 已跳过过期任务", body: "「\(task.title)」因休眠超时未补发")
                return record
            }
        }

        let env = AppPaths.buildExecutionEnvironment()
        let codexTargets = task.targets.filter { $0.provider == .codex && $0.kind == .existingSession }

        // 自动拉起 Codex 桌面端并等待就绪、激活目标窗口（多目标仅准备一次，避免并发重复拉起）
        if task.autoLaunchCodexDesktop && task.deliveryMode != .cliResumeOnly && !codexTargets.isEmpty {
            let prep = registry.codex.ensureDesktopReadyAndActivateSessions(
                threadIds: codexTargets.map(\.threadId),
                logHandler: { msg in appendLog(msg) }
            )
            appendLog("桌面端预热完成：running=\(prep.desktopRunning), appServerReady=\(prep.appServerReady), launched=\(prep.launchedApp), activated=\(prep.activatedThreadIds.count)/\(codexTargets.count), elapsed=\(prep.elapsedSeconds)s")
        }

        let beforeCodexUpdatedMap = registry.codex.threadUpdatedAtMap(for: codexTargets.map(\.threadId))

        var usedCodexFallback = false
        var outcomes: [ProviderDeliveryOutcome] = []

        switch task.dispatchOrder {
        case .parallel:
            let lock = NSLock()
            var indexed = [Int: ProviderDeliveryOutcome]()
            let group = DispatchGroup()

            for (idx, target) in task.targets.enumerated() {
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let out = self.runSingleTarget(task: task, target: target, runTag: tsTag, env: env)
                    lock.lock()
                    indexed[idx] = out
                    if out.usedCLIFallback { usedCodexFallback = true }
                    lock.unlock()
                    group.leave()
                }
            }
            group.wait()
            outcomes = (0..<task.targets.count).compactMap { indexed[$0] }

        case .serial(let delaySeconds):
            for (idx, target) in task.targets.enumerated() {
                let out = runSingleTarget(task: task, target: target, runTag: tsTag, env: env)
                if out.usedCLIFallback { usedCodexFallback = true }
                outcomes.append(out)
                if idx + 1 < task.targets.count && delaySeconds > 0 {
                    appendLog("串行间隔 \(delaySeconds) 秒…")
                    Thread.sleep(forTimeInterval: TimeInterval(delaySeconds))
                }
            }
        }

        var verifiedResults = outcomes.map(\.result)

        // Codex queue 8 秒后三联复核：queue_1.sqlite 残留 + state_5.sqlite 更新 + logs_2.sqlite 是否再次命中限额
        let codexQueuedIds = zip(outcomes, verifiedResults)
            .filter { $0.0.needsQueueVerification && $0.1.provider == .codex && $0.1.exitCode == 0 }
            .map { $0.1.threadId }

        if !codexQueuedIds.isEmpty {
            appendLog("Codex queue 已投递 \(codexQueuedIds.count) 个窗口，等待 8 秒复核消费与限额状态…")
            Thread.sleep(forTimeInterval: 8)
            let remaining = registry.codex.queuedItemCount(for: codexQueuedIds)
            let afterMap = registry.codex.threadUpdatedAtMap(for: codexQueuedIds)
            let hitLimitSet = registry.codex.threadsHitLimitSince(threadIds: codexQueuedIds, sinceEpochSeconds: startEpoch - 2)
            appendLog("8 秒复核结果：队列残留=\(remaining.map(String.init) ?? "未知")，再次命中限额窗口数=\(hitLimitSet.count)")

            for i in verifiedResults.indices {
                guard verifiedResults[i].provider == .codex && verifiedResults[i].method == "queue" && verifiedResults[i].exitCode == 0 else {
                    continue
                }
                let tid = verifiedResults[i].threadId
                let beforeTs = beforeCodexUpdatedMap[tid] ?? 0
                let afterTs = afterMap[tid] ?? 0
                let updatedAdvanced = afterTs > beforeTs
                let queueEmpty = (remaining == 0)

                if hitLimitSet.contains(tid) {
                    verifiedResults[i].hitUsageLimitAgain = true
                    verifiedResults[i].consumedConfirmed = true
                    verifiedResults[i].exitCode = 42
                    verifiedResults[i].summary = "桌面端已接收，但服务端限额尚未解封"
                } else if queueEmpty && updatedAdvanced {
                    verifiedResults[i].consumedConfirmed = true
                    verifiedResults[i].summary = "已入队并确认被桌面端消费执行"
                } else if queueEmpty {
                    verifiedResults[i].consumedConfirmed = true
                    verifiedResults[i].summary = "队列已消费清空"
                } else if updatedAdvanced {
                    verifiedResults[i].consumedConfirmed = true
                    verifiedResults[i].summary = "会话时间戳已更新"
                } else {
                    verifiedResults[i].consumedConfirmed = false
                    verifiedResults[i].summary = "已入队（8 秒内未确认消费，可能窗口未在桌面端激活）"
                }
            }
        }

        for r in verifiedResults {
            appendLog("[\(r.provider.displayName)] \(r.threadName) (\(r.threadId)): method=\(r.method), rc=\(r.exitCode), confirmed=\(r.consumedConfirmed), limitAgain=\(r.hitUsageLimitAgain) — \(r.summary)")
        }

        if usedCodexFallback && task.reopenChatGPTAfterFallback {
            if let appPath = AppPaths.resolveCodexDesktopAppPath() {
                appendLog("Codex CLI 兜底续跑完成，尝试重新打开桌面端：\(appPath)…")
                _ = ShellRunner.run("/usr/bin/open", arguments: ["-a", appPath])
            }
        }

        // 检查是否因限额尚未解封需要安排自动退避重试
        let anyHitLimit = verifiedResults.contains(where: \.hitUsageLimitAgain)
        var scheduledRetryAt: Date? = nil
        if anyHitLimit, let delayMin = task.retryPolicy.nextDelayMinutes(afterAttempt: retryAttempt) {
            let retryDate = Date().addingTimeInterval(TimeInterval(delayMin * 60))
            do {
                try launchd.scheduleRetryAgent(task: task, at: retryDate, nextAttempt: retryAttempt + 1)
                scheduledRetryAt = retryDate
                appendLog("检测到限额尚未解封，已自动安排 \(delayMin) 分钟后退避重试（第 \(retryAttempt + 1)/\(task.retryPolicy.backoffMinutes.count) 次，预计 \(Self.logTimestamp(retryDate))）。")
            } catch {
                appendLog("安排退避重试失败：\(error.localizedDescription)")
            }
        } else if retryAttempt > 0 {
            appendLog("重试轮次结束，清理重试 LaunchAgent：\(task.retryLaunchdLabel)")
            launchd.cleanupOnceTaskAgentAsync(label: task.retryLaunchdLabel)
        }

        let overallSuccess = !verifiedResults.isEmpty && verifiedResults.allSatisfy { $0.exitCode == 0 && !$0.hitUsageLimitAgain }
        let finishedAt = Date()
        appendLog("任务执行结束：overallSuccess=\(overallSuccess)")

        let record = RunRecord(
            id: runId,
            taskId: task.id,
            taskTitle: task.title,
            startedAt: startedAt,
            finishedAt: finishedAt,
            overallSuccess: overallSuccess,
            retryAttempt: retryAttempt,
            scheduledRetryAt: scheduledRetryAt,
            logPath: mainLogURL.path,
            targetResults: verifiedResults
        )
        try? store.appendHistory(record)

        // 若单次任务已正常结束（或不再安排重试），则停用并清理主任务 plist
        if scheduledRetryAt == nil {
            markOnceTaskCompletedIfNeeded(task: task, finishedAt: finishedAt, triggeredManually: triggeredManually)
            if task.isOnce && !triggeredManually && retryAttempt == 0 {
                appendLog("一次性任务完成，清理 LaunchAgent：\(task.launchdLabel)")
                launchd.cleanupOnceTaskAgentAsync(label: task.launchdLabel)
            }
        } else if task.isOnce && !triggeredManually && retryAttempt == 0 {
            // 已转入 retry agent，原定时刻 plist 先清理避免多余驻留
            launchd.cleanupOnceTaskAgentAsync(label: task.launchdLabel)
        }

        let successCount = verifiedResults.filter { $0.exitCode == 0 && !$0.hitUsageLimitAgain }.count
        if let retryDate = scheduledRetryAt {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            sendNotification(
                title: "PromptBell 将自动重试",
                body: "「\(task.title)」仍命中限额，将于 \(f.string(from: retryDate)) 重试"
            )
        } else {
            sendNotification(
                title: overallSuccess ? "PromptBell 已发送" : "PromptBell 执行异常",
                body: "「\(task.title)」成功 \(successCount)/\(verifiedResults.count) 个目标"
            )
        }

        return record
    }

    private func runSingleTarget(
        task: ScheduledTask,
        target: TaskTarget,
        runTag: String,
        env: [String: String]
    ) -> ProviderDeliveryOutcome {
        let shortId = String((target.threadId.isEmpty ? target.id.uuidString : target.threadId).prefix(8))
        let targetLogURL = paths.logsDirectory.appendingPathComponent("run_\(task.shortId)_\(runTag)_\(shortId).log")
        let promptURL = store.promptURL(fileName: target.promptFileName)

        guard let prompt = store.loadPrompt(fileName: target.promptFileName),
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let msg = "提示词文件缺失或为空：\(target.promptFileName)"
            try? msg.write(to: targetLogURL, atomically: true, encoding: .utf8)
            return ProviderDeliveryOutcome(result: TargetRunResult(
                provider: target.provider,
                threadId: target.threadId,
                threadName: target.threadName,
                method: "skipped",
                exitCode: -1,
                consumedConfirmed: false,
                logPath: targetLogURL.path,
                summary: msg
            ))
        }

        let provider = registry.provider(for: target.provider)
        let ctx = DeliveryContext(
            task: task,
            target: target,
            prompt: prompt,
            promptFileURL: promptURL,
            logFileURL: targetLogURL,
            environment: env
        )
        return provider.deliver(ctx)
    }

    private func markOnceTaskCompletedIfNeeded(task: ScheduledTask, finishedAt: Date, triggeredManually: Bool) {
        var allTasks = store.loadTasks()
        if let idx = allTasks.firstIndex(where: { $0.id == task.id }) {
            allTasks[idx].lastRunAt = finishedAt
            if allTasks[idx].isOnce && !triggeredManually {
                allTasks[idx].enabled = false
            }
            try? store.saveTasks(allTasks)
        }
    }

    private func sendNotification(title: String, body: String) {
        let safeTitle = title.replacingOccurrences(of: "\"", with: "\\\"")
        let safeBody = body.replacingOccurrences(of: "\"", with: "\\\"")
        let script = "display notification \"\(safeBody)\" with title \"\(safeTitle)\""
        _ = ShellRunner.run("/usr/bin/osascript", arguments: ["-e", script], timeoutSeconds: 5)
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
