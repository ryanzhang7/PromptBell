import Foundation
import PromptBellCore

func printUsage() {
    print("""
    promptbell-runner — PromptBell 无界面命令行与 launchd 执行器

    用法:
      promptbell-runner run <task-uuid> [--manual] [--retry-attempt N]   执行指定定时任务
      promptbell-runner preflight                                        检查各 AI Provider 状态与二进制路径
      promptbell-runner sessions [--provider codex|claudeCode|geminiCLI] 列出检测到的本地会话
      promptbell-runner limits                                           检测各 AI 最新限额重置时间
      promptbell-runner quota                                            读取各 AI 本地额度与近 7 日用量遥测
      promptbell-runner list                                             列出已保存任务与最近历史
      promptbell-runner migrate                                          从旧版 CodexScheduler 无损迁移任务并同步 launchd
    """)
}

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else {
    printUsage()
    exit(1)
}

let paths = AppPaths.default
let store = TaskStore(paths: paths)
let registry = ProviderRegistry(paths: paths)
let launchd = LaunchdManager(paths: paths)
let executor = TaskExecutor(paths: paths)

switch cmd {
case "run":
    guard args.count >= 2, let taskId = UUID(uuidString: args[1]) else {
        fputs("错误：请提供有效的任务 UUID。\n", stderr)
        exit(2)
    }
    let manual = args.contains("--manual")
    var retryAttempt = 0
    if let idx = args.firstIndex(of: "--retry-attempt"), idx + 1 < args.count, let parsed = Int(args[idx + 1]) {
        retryAttempt = parsed
    }
    do {
        let record = try executor.execute(taskId: taskId, triggeredManually: manual, retryAttempt: retryAttempt)
        print("Task「\(record.taskTitle)」finished. overallSuccess=\(record.overallSuccess), retryAttempt=\(record.retryAttempt), log=\(record.logPath)")
        for r in record.targetResults {
            print("  - [\(r.provider.displayName)/\(r.method)] \(r.threadName): rc=\(r.exitCode), confirmed=\(r.consumedConfirmed), limitAgain=\(r.hitUsageLimitAgain) — \(r.summary)")
        }
        if let retryAt = record.scheduledRetryAt {
            print("  -> Scheduled backoff retry at: \(retryAt)")
        }
        exit(record.overallSuccess ? 0 : 1)
    } catch {
        fputs("执行失败：\(error.localizedDescription)\n", stderr)
        exit(1)
    }

case "preflight":
    print("=== PromptBell Preflight ===")
    print("data_dir: \(paths.baseDirectory.path)")
    print("runner_binary: \(AppPaths.resolveRunnerBinary())")
    for status in registry.allStatuses() {
        let inst = status.installed ? "yes" : "no"
        let desk = status.desktopRunning ? "running" : "stopped"
        print("[\(status.provider.displayName)] installed=\(inst), desktop=\(desk), sessions=\(status.sessionCount), loaded=\(status.loadedCount), bin=\(status.binaryPath ?? "N/A"), ver=\(status.version ?? "N/A")")
    }

case "sessions":
    var filterProvider: ProviderID? = nil
    if let idx = args.firstIndex(of: "--provider"), idx + 1 < args.count {
        filterProvider = ProviderID(rawValue: args[idx + 1])
    }
    let sessions: [AgentSession]
    if let p = filterProvider {
        sessions = registry.provider(for: p).listSessions(limit: 40)
    } else {
        sessions = registry.allSessions(limitPerProvider: 30)
    }
    let df = DateFormatter()
    df.dateFormat = "MM-dd HH:mm"
    for s in sessions {
        let state = s.isLoadedInDesktop ? "[已加载]" : "[会话]"
        let tok = s.formattedTokens.map { " (\($0))" } ?? ""
        print("[\(s.provider.displayName)]\(state) \(s.name)\(tok) | \(s.sessionId) | \(s.shortCwd) | \(df.string(from: s.updatedAt))")
    }

case "limits":
    var found = false
    for p in [registry.codex as any AgentProvider, registry.claudeCode] {
        if let info = p.detectLatestUsageLimit(lookbackHours: 24) {
            found = true
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd HH:mm:ss"
            print("[\(info.provider.displayName)] detected=\(df.string(from: info.detectedAt)) reset=\(df.string(from: info.resetAt)) recommended=\(df.string(from: info.recommendedResumeDate)) future=\(info.isFuture ? "yes" : "no")")
            print("  raw: \(info.rawMessage)")
        }
    }
    if !found {
        print("最近 24 小时未检测到限额记录。")
    }

case "quota":
    let monitor = QuotaMonitor(paths: paths)
    let start = Date()
    let snapshots = monitor.collectAllSnapshots()
    let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
    let df = DateFormatter()
    df.dateFormat = "MM-dd HH:mm"
    print("=== PromptBell Local Quota Telemetry (\(elapsedMs)ms) ===")
    for s in snapshots {
        let pStr = s.effectivePrimaryRemainingPercent().map { String(format: "%.0f%% left", $0) } ?? "N/A"
        let sStr = s.effectiveSecondaryRemainingPercent().map { String(format: "%.0f%% left", $0) } ?? "N/A"
        let resetStr = s.effectivePrimaryResetDate().map { df.string(from: $0) } ?? "-"
        let plan = s.planType ?? "-"
        let comp = s.companionSourceName.map { " +\($0)(\(s.companionTodayTurns)t)" } ?? ""
        print("[\(s.provider.displayName)\(comp)] source=\(s.source.rawValue), plan=\(plan), 5h=\(pStr) (reset=\(resetStr)), 7d=\(sStr), 5hTurns=\(s.windowTurns), todayTurns=\(s.todayTurns), todayTok=\(s.todayTokens)")
    }

case "list":
    let tasks = store.loadTasks()
    print("=== 定时任务 (\(tasks.count)) ===")
    for t in tasks {
        let status = t.enabled ? "启用" : "停用"
        let provs = t.involvedProviders.map(\.displayName).joined(separator: "+")
        print("[\(status)] [\(provs)] \(t.title) | targets=\(t.targets.count) | id=\(t.id.uuidString)")
    }
    let history = store.loadHistory()
    print("=== 最近执行历史 (\(history.count)) ===")
    let df = DateFormatter()
    df.dateFormat = "MM-dd HH:mm:ss"
    for h in history.prefix(10) {
        let ok = h.overallSuccess ? "成功" : (h.scheduledRetryAt != nil ? "待重试" : "失败")
        print("[\(ok)] \(df.string(from: h.startedAt)) \(h.taskTitle) (\(h.targetResults.count) 个目标)")
    }

case "migrate":
    let report = store.migrateLegacyCodexSchedulerIfNeeded()
    print("migration: \(report.note)")
    let tasks = store.loadTasks()
    var synced = 0
    for task in tasks where task.enabled && task.nextFireDate() != nil {
        do {
            try launchd.syncTaskAgent(task: task)
            synced += 1
            print("synced launchd task: \(task.title) -> \(task.launchdLabel)")
        } catch {
            fputs("sync failed for \(task.title): \(error.localizedDescription)\n", stderr)
        }
    }
    if launchd.hasLegacyLoginAgent() {
        do {
            try launchd.setLoginAgentEnabled(true)
            print("migrated login LaunchAgent -> \(AppPaths.loginAgentLabel)")
        } catch {
            fputs("login agent migrate failed: \(error.localizedDescription)\n", stderr)
        }
    }
    print("done. synced_active_tasks=\(synced)")

default:
    printUsage()
    exit(1)
}
