import Foundation
import SwiftUI
import CodexSchedulerCore

public enum DashboardSection: String, CaseIterable, Identifiable {
    case tasks = "待执行任务"
    case history = "执行历史"
    case threads = "Codex 窗口"
    case templates = "提示词模板"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .tasks: return "calendar.badge.clock"
        case .history: return "clock.arrow.circlepath"
        case .threads: return "bubble.left.and.text.bubble.right"
        case .templates: return "doc.text"
        }
    }
}

public struct EditorDraftContext: Identifiable {
    public let id = UUID()
    public let editingTask: ScheduledTask?
    public let initialThreads: [CodexThread]
    public let initialDate: Date?
    public let initialPromptText: String?

    public init(
        editingTask: ScheduledTask? = nil,
        initialThreads: [CodexThread] = [],
        initialDate: Date? = nil,
        initialPromptText: String? = nil
    ) {
        self.editingTask = editingTask
        self.initialThreads = initialThreads
        self.initialDate = initialDate
        self.initialPromptText = initialPromptText
    }
}

@MainActor
public final class AppViewModel: ObservableObject {
    @Published public var threads: [CodexThread] = []
    @Published public var usageLimit: UsageLimitInfo?
    @Published public var tasks: [ScheduledTask] = []
    @Published public var history: [RunRecord] = []
    @Published public var templates: [PromptTemplate] = []
    @Published public var isDesktopRunning: Bool = false
    @Published public var codexVersion: String?
    @Published public var codexBinaryPath: String?

    @Published public var preventIdleSleep: Bool = true
    @Published public var sleepAssertionActive: Bool = false
    @Published public var loginItemEnabled: Bool = false

    @Published public var selectedSection: DashboardSection = .tasks
    @Published public var editorContext: EditorDraftContext?
    @Published public var runningTaskIds: Set<UUID> = []
    @Published public var bannerMessage: String?
    @Published public var bannerIsError: Bool = false
    @Published public var isRefreshing: Bool = false
    @Published public var now: Date = Date()

    public let paths = AppPaths.default
    public let store = TaskStore()
    public let inspector = CodexInspector()
    public let launchd = LaunchdManager()
    public let executor = TaskExecutor()
    private let sleepPreventor = SleepPreventor()

    private var refreshTimer: Timer?
    private var tickTimer: Timer?
    public var onStatusBarTitleUpdate: ((String) -> Void)?
    public var onRequestOpenDashboard: (() -> Void)?

    public init() {
        let prefs = store.loadPreferences()
        self.preventIdleSleep = prefs.preventIdleSleep
        self.loginItemEnabled = launchd.isLoginAgentEnabled()
        self.tasks = store.loadTasks()
        self.history = store.loadHistory()
        self.templates = store.loadTemplates()
        startTimers()
        refreshAll()
    }

    private func startTimers() {
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAll()
            }
        }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.now = Date()
                self.updateMenuBarTitle()
                self.syncSleepPrevention()
            }
        }
    }

    public var activeTasks: [ScheduledTask] {
        tasks
            .filter { $0.enabled && $0.nextFireDate(after: now) != nil }
            .sorted { ($0.nextFireDate(after: now) ?? .distantFuture) < ($1.nextFireDate(after: now) ?? .distantFuture) }
    }

    public var inactiveTasks: [ScheduledTask] {
        tasks.filter { !($0.enabled && $0.nextFireDate(after: now) != nil) }
    }

    public var loadedThreads: [CodexThread] {
        threads.filter(\.isLoadedInDesktop)
    }

    public func refreshAll() {
        guard !isRefreshing else { return }
        isRefreshing = true
        let inspector = self.inspector
        let store = self.store
        let launchd = self.launchd

        Task.detached(priority: .userInitiated) {
            let loadedThreads = inspector.listThreads(limit: 80)
            let limitInfo = inspector.detectLatestUsageLimit()
            let desktopRunning = inspector.isChatGPTDesktopRunning()
            let version = inspector.codexVersion()
            let binary = AppPaths.resolveCodexBinary()
            let storedTasks = store.loadTasks()
            let storedHistory = store.loadHistory()
            let storedTemplates = store.loadTemplates()
            let loginOn = launchd.isLoginAgentEnabled()

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.threads = loadedThreads
                self.usageLimit = limitInfo
                self.isDesktopRunning = desktopRunning
                self.codexVersion = version
                self.codexBinaryPath = binary
                self.tasks = storedTasks
                self.history = storedHistory
                self.templates = storedTemplates
                self.loginItemEnabled = loginOn
                self.now = Date()
                self.isRefreshing = false
                self.updateMenuBarTitle()
                self.syncSleepPrevention()
            }
        }
    }

    public func updateMenuBarTitle() {
        guard let nextDate = activeTasks.first?.nextFireDate(after: now) else {
            onStatusBarTitleUpdate?("")
            return
        }
        let delta = nextDate.timeIntervalSince(now)
        if delta <= 0 {
            onStatusBarTitleUpdate?("")
            return
        }
        if delta < 60 {
            onStatusBarTitleUpdate?("<1m")
        } else if delta < 3600 {
            onStatusBarTitleUpdate?("\(Int(ceil(delta / 60)))m")
        } else if delta < 24 * 3600 {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            onStatusBarTitleUpdate?(f.string(from: nextDate))
        } else {
            onStatusBarTitleUpdate?("")
        }
    }

    public func syncSleepPrevention() {
        let hasUpcomingWithin24h = activeTasks.contains { task in
            guard let next = task.nextFireDate(after: now) else { return false }
            return next.timeIntervalSince(now) <= 24 * 3600
        }
        let shouldPrevent = preventIdleSleep && hasUpcomingWithin24h
        sleepPreventor.sync(shouldPrevent: shouldPrevent)
        sleepAssertionActive = sleepPreventor.active
    }

    public func setPreventIdleSleep(_ enabled: Bool) {
        preventIdleSleep = enabled
        try? store.savePreferences(AppPreferences(preventIdleSleep: enabled))
        syncSleepPrevention()
    }

    public func setLoginItemEnabled(_ enabled: Bool) {
        do {
            try launchd.setLoginAgentEnabled(enabled)
            loginItemEnabled = launchd.isLoginAgentEnabled()
            showBanner(enabled ? "已开启登录自动启动（重启/重新登录后生效）" : "已关闭登录自动启动")
        } catch {
            showBanner("切换登录自启失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - Task CRUD

    public func saveTask(_ task: ScheduledTask, promptsByTargetId: [UUID: String]) {
        do {
            let saved = try store.upsertTask(task, promptsByTargetId: promptsByTargetId)
            try launchd.syncTaskAgent(task: saved)
            tasks = store.loadTasks()
            updateMenuBarTitle()
            syncSleepPrevention()
            showBanner("已保存任务「\(saved.title)」并同步至系统定时调度")
        } catch {
            showBanner("保存任务失败：\(error.localizedDescription)", isError: true)
        }
    }

    public func toggleTask(_ task: ScheduledTask) {
        var updated = task
        updated.enabled.toggle()
        if updated.enabled, case .once(let date) = updated.schedule, date <= Date() {
            showBanner("该单次任务的设定时间已过，请点「编辑」更新触发时间后再启用。", isError: true)
            return
        }
        do {
            var all = store.loadTasks()
            if let idx = all.firstIndex(where: { $0.id == updated.id }) {
                all[idx] = updated
                try store.saveTasks(all)
                try launchd.syncTaskAgent(task: updated)
                tasks = all
                updateMenuBarTitle()
                syncSleepPrevention()
                showBanner(updated.enabled ? "已启用「\(updated.title)」" : "已暂停「\(updated.title)」")
            }
        } catch {
            showBanner("更新任务状态失败：\(error.localizedDescription)", isError: true)
        }
    }

    public func deleteTask(_ task: ScheduledTask) {
        launchd.removeTaskAgent(label: task.launchdLabel)
        do {
            try store.deleteTask(id: task.id)
            tasks = store.loadTasks()
            updateMenuBarTitle()
            syncSleepPrevention()
            showBanner("已删除任务「\(task.title)」并卸载定时项")
        } catch {
            showBanner("删除任务失败：\(error.localizedDescription)", isError: true)
        }
    }

    public func duplicateTask(_ task: ScheduledTask) {
        let newId = UUID()
        var newTargets: [TaskTarget] = []
        var prompts: [UUID: String] = [:]
        for oldTarget in task.targets {
            let tid = UUID()
            let fn = store.promptFileName(taskId: newId, targetId: tid)
            let content = store.loadPrompt(fileName: oldTarget.promptFileName) ?? oldTarget.promptPreview
            prompts[tid] = content
            newTargets.append(TaskTarget(
                id: tid,
                threadId: oldTarget.threadId,
                threadName: oldTarget.threadName,
                cwd: oldTarget.cwd,
                reasoningEffort: oldTarget.reasoningEffort,
                promptPreview: oldTarget.promptPreview,
                promptFileName: fn
            ))
        }
        let nextSchedule: ScheduleKind
        if case .once = task.schedule {
            nextSchedule = .once(Date().addingTimeInterval(3600))
        } else {
            nextSchedule = task.schedule
        }
        let copy = ScheduledTask(
            id: newId,
            title: "\(task.title)（副本）",
            enabled: false,
            schedule: nextSchedule,
            dispatchOrder: task.dispatchOrder,
            deliveryMode: task.deliveryMode,
            reopenChatGPTAfterFallback: task.reopenChatGPTAfterFallback,
            targets: newTargets
        )
        saveTask(copy, promptsByTargetId: prompts)
    }

    public func runTaskNow(_ task: ScheduledTask) {
        guard !runningTaskIds.contains(task.id) else { return }
        runningTaskIds.insert(task.id)
        showBanner("正在立即执行「\(task.title)」…")
        let executor = self.executor
        let taskId = task.id

        Task.detached(priority: .userInitiated) {
            do {
                let record = try executor.execute(taskId: taskId, triggeredManually: true)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.runningTaskIds.remove(taskId)
                    self.tasks = self.store.loadTasks()
                    self.history = self.store.loadHistory()
                    let okCount = record.targetResults.filter { $0.exitCode == 0 }.count
                    self.showBanner(
                        "「\(record.taskTitle)」执行完成：成功 \(okCount)/\(record.targetResults.count) 个窗口",
                        isError: !record.overallSuccess
                    )
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.runningTaskIds.remove(taskId)
                    self.showBanner("执行失败：\(error.localizedDescription)", isError: true)
                }
            }
        }
    }

    // MARK: - Templates

    public func saveTemplate(_ template: PromptTemplate) {
        var list = templates
        if let idx = list.firstIndex(where: { $0.id == template.id }) {
            list[idx] = template
        } else {
            list.append(template)
        }
        do {
            try store.saveTemplates(list)
            templates = list
            showBanner("已保存模板「\(template.name)」")
        } catch {
            showBanner("保存模板失败：\(error.localizedDescription)", isError: true)
        }
    }

    public func deleteTemplate(_ template: PromptTemplate) {
        var list = templates
        list.removeAll { $0.id == template.id }
        do {
            try store.saveTemplates(list)
            templates = list
        } catch {
            showBanner("删除模板失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - Quick Launch Editor Helpers

    public func openNewTaskEditor(
        preselectedThreads: [CodexThread] = [],
        initialDate: Date? = nil,
        initialPromptText: String? = nil
    ) {
        selectedSection = .tasks
        onRequestOpenDashboard?()
        editorContext = EditorDraftContext(
            editingTask: nil,
            initialThreads: preselectedThreads,
            initialDate: initialDate,
            initialPromptText: initialPromptText
        )
    }

    public func openEditTaskEditor(_ task: ScheduledTask) {
        selectedSection = .tasks
        onRequestOpenDashboard?()
        editorContext = EditorDraftContext(editingTask: task)
    }

    public func openQuickLimitResumeEditor() {
        let targetDate = usageLimit?.recommendedResumeDate ?? Date().addingTimeInterval(3600)
        let preselected = loadedThreads.isEmpty ? Array(threads.prefix(2)) : loadedThreads
        openNewTaskEditor(
            preselectedThreads: preselected,
            initialDate: targetDate,
            initialPromptText: "继续"
        )
    }

    public func showBanner(_ message: String, isError: Bool = false) {
        bannerMessage = message
        bannerIsError = isError
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.bannerMessage == message {
                self?.bannerMessage = nil
            }
        }
    }

    public func countdownText(to date: Date) -> String {
        let delta = Int(date.timeIntervalSince(now))
        if delta <= 0 { return "即将触发" }
        let days = delta / 86400
        let hours = (delta % 86400) / 3600
        let mins = (delta % 3600) / 60
        if days > 0 {
            return "\(days)天 \(hours)小时后"
        } else if hours > 0 {
            return "\(hours)小时 \(mins)分钟后"
        } else if mins > 0 {
            return "\(mins)分钟后"
        } else {
            return "\(delta)秒后"
        }
    }
}
