import Foundation
import CodexSchedulerCore

func printUsage() {
    print("""
    codex-scheduler-runner — CodexScheduler 无界面命令行执行器

    用法:
      codex-scheduler-runner run <task-uuid> [--manual]   执行指定定时任务
      codex-scheduler-runner preflight                    检查 Codex 二进制、数据库与桌面端状态
      codex-scheduler-runner threads                      列出检测到的 Codex 会话及加载状态
      codex-scheduler-runner limit                        检测最近一次限额重置时间
      codex-scheduler-runner list                         列出已保存的任务与最近历史
    """)
}

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else {
    printUsage()
    exit(1)
}

let paths = AppPaths.default
let inspector = CodexInspector(paths: paths)
let store = TaskStore(paths: paths)
let executor = TaskExecutor(paths: paths)

switch cmd {
case "run":
    guard args.count >= 2, let taskId = UUID(uuidString: args[1]) else {
        fputs("错误：请提供有效的任务 UUID。\n", stderr)
        exit(2)
    }
    let manual = args.contains("--manual")
    do {
        let record = try executor.execute(taskId: taskId, triggeredManually: manual)
        print("Task「\(record.taskTitle)」finished. overallSuccess=\(record.overallSuccess), log=\(record.logPath)")
        for r in record.targetResults {
            print("  - [\(r.method)] \(r.threadName) (\(r.threadId)): rc=\(r.exitCode), confirmed=\(r.consumedConfirmed) — \(r.summary)")
        }
        exit(record.overallSuccess ? 0 : 1)
    } catch {
        fputs("执行失败：\(error.localizedDescription)\n", stderr)
        exit(1)
    }

case "preflight":
    print("=== CodexScheduler Preflight ===")
    print("codex_home: \(paths.codexHomeDirectory.path)")
    print("data_dir: \(paths.baseDirectory.path)")
    print("codex_binary: \(AppPaths.resolveCodexBinary() ?? "NOT FOUND")")
    print("codex_version: \(inspector.codexVersion() ?? "UNKNOWN")")
    print("runner_binary: \(AppPaths.resolveRunnerBinary())")
    print("desktop_running: \(inspector.isChatGPTDesktopRunning() ? "yes" : "no")")
    print("state_db_exists: \(FileManager.default.fileExists(atPath: paths.codexStateDB.path) ? "yes" : "no")")
    print("state_threads_total: \(inspector.totalThreadsCount().map(String.init) ?? "ERROR")")
    print("active_locked_threads: \(inspector.activeLockedThreadIds().count)")
    print("queue_db_exists: \(FileManager.default.fileExists(atPath: paths.codexQueueDB.path) ? "yes" : "no")")
    print("logs_db_exists: \(FileManager.default.fileExists(atPath: paths.codexLogsDB.path) ? "yes" : "no")")

case "threads":
    let threads = inspector.listThreads(limit: 40)
    if threads.isEmpty {
        print("未检测到可用的 Codex 会话。")
    } else {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        for t in threads {
            let badge = t.isLoadedInDesktop ? "[已加载]" : "[未加载]"
            let pin = t.isPinned ? "📌 " : ""
            print("\(badge) \(pin)\(t.name) | \(t.id) | \(t.shortCwd) | \(t.model)/\(t.reasoningEffort) | \(df.string(from: t.updatedAt))")
        }
    }

case "limit":
    if let info = inspector.detectLatestUsageLimit() {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        print("detected_at: \(df.string(from: info.detectedAt))")
        print("reset_at: \(df.string(from: info.resetAt))")
        print("recommended_resume_at: \(df.string(from: info.recommendedResumeDate))")
        print("is_future: \(info.isFuture ? "yes" : "no")")
        print("raw: \(info.rawMessage)")
    } else {
        print("最近 24 小时未检测到限额记录。")
    }

case "list":
    let tasks = store.loadTasks()
    print("=== 定时任务 (\(tasks.count)) ===")
    for t in tasks {
        let status = t.enabled ? "启用" : "停用"
        print("[\(status)] \(t.title) | \(t.schedule.displayText) | 目标数: \(t.targets.count) | id=\(t.id.uuidString)")
    }
    let history = store.loadHistory()
    print("=== 最近执行历史 (\(history.count)) ===")
    let df = DateFormatter()
    df.dateFormat = "MM-dd HH:mm:ss"
    for h in history.prefix(10) {
        let ok = h.overallSuccess ? "成功" : "失败"
        print("[\(ok)] \(df.string(from: h.startedAt)) \(h.taskTitle) (\(h.targetResults.count) 个目标) -> \(h.logPath)")
    }

default:
    printUsage()
    exit(1)
}
