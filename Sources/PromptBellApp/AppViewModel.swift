import Foundation
import SwiftUI
import PromptBellCore

public enum DashboardSection: String, CaseIterable, Identifiable {
    case tasks
    case history
    case sessions
    case templates

    public var id: String { rawValue }

    public func title(_ l: L10n) -> String {
        switch self {
        case .tasks: return l.t("待执行任务", "Scheduled")
        case .history: return l.t("执行历史", "History")
        case .sessions: return l.t("AI 会话", "Sessions")
        case .templates: return l.t("提示词模板", "Templates")
        }
    }

    public var icon: String {
        switch self {
        case .tasks: return "bell.badge.fill"
        case .history: return "clock.arrow.circlepath"
        case .sessions: return "bubble.left.and.text.bubble.right"
        case .templates: return "doc.text"
        }
    }
}

public struct EditorDraftContext: Identifiable {
    public let id = UUID()
    public let editingTask: ScheduledTask?
    public let initialSessions: [AgentSession]
    public let initialDate: Date?
    public let initialPromptText: String?
    public let startWithNewBlankTaskProvider: ProviderID?

    public init(
        editingTask: ScheduledTask? = nil,
        initialSessions: [AgentSession] = [],
        initialDate: Date? = nil,
        initialPromptText: String? = nil,
        startWithNewBlankTaskProvider: ProviderID? = nil
    ) {
        self.editingTask = editingTask
        self.initialSessions = initialSessions
        self.initialDate = initialDate
        self.initialPromptText = initialPromptText
        self.startWithNewBlankTaskProvider = startWithNewBlankTaskProvider
    }
}

@MainActor
public final class AppViewModel: ObservableObject {
    @Published public var providerStatuses: [ProviderStatus] = []
    @Published public var sessions: [AgentSession] = []
    @Published public var tasks: [ScheduledTask] = []
    @Published public var history: [RunRecord] = []
    @Published public var templates: [PromptTemplate] = []

    @Published public var preventIdleSleep: Bool = true
    @Published public var sleepAssertionActive: Bool = false
    @Published public var loginItemEnabled: Bool = false
    @Published public var language: AppLanguage = .system

    @Published public var selectedSection: DashboardSection = .tasks
    @Published public var editorContext: EditorDraftContext?
    @Published public var runningTaskIds: Set<UUID> = []
    @Published public var bannerMessage: String?
    @Published public var bannerIsError: Bool = false
    @Published public var isRefreshing: Bool = false
    @Published public var now: Date = Date()

    public let paths = AppPaths.default
    public let store = TaskStore()
    public let registry = ProviderRegistry()
    public let launchd = LaunchdManager()
    public let executor = TaskExecutor()
    private let sleepPreventor = SleepPreventor()

    private var refreshTimer: Timer?
    private var tickTimer: Timer?
    public var onStatusBarTitleUpdate: ((String, Bool) -> Void)?
    public var onRequestOpenDashboard: (() -> Void)?

    public var l10n: L10n { L10n(language: language) }

    public init() {
        let migration = store.migrateLegacyCodexSchedulerIfNeeded()
        if migration.migrated {
            for t in store.loadTasks() where t.enabled && t.nextFireDate() != nil {
                try? launchd.syncTaskAgent(task: t)
            }
            if launchd.hasLegacyLoginAgent() {
                try? launchd.setLoginAgentEnabled(true)
            }
        }

        let prefs = store.loadPreferences()
        self.preventIdleSleep = prefs.preventIdleSleep
        self.language = prefs.language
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

    public var loadedCodexSessions: [AgentSession] {
        sessions.filter { $0.provider == .codex && $0.isLoadedInDesktop }
    }

    public var activeUsageLimits: [UsageLimitInfo] {
        providerStatuses
            .compactMap(\.usageLimit)
            .filter(\.isFuture)
            .sorted { $0.resetAt < $1.resetAt }
    }

    public var primaryFutureLimit: UsageLimitInfo? {
        activeUsageLimits.first
    }

    public func refreshAll() {
        guard !isRefreshing else { return }
        isRefreshing = true
        let registry = self.registry
        let store = self.store
        let launchd = self.launchd

        Task.detached(priority: .userInitiated) {
            let statuses = registry.allStatuses()
            let allSessions = registry.allSessions(limitPerProvider: 50)
            let storedTasks = store.loadTasks()
            let storedHistory = store.loadHistory()
            let storedTemplates = store.loadTemplates()
            let loginOn = launchd.isLoginAgentEnabled()

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.providerStatuses = statuses
                self.sessions = allSessions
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
        let hasLimit = primaryFutureLimit != nil
        guard let nextDate = activeTasks.first?.nextFireDate(after: now) else {
            onStatusBarTitleUpdate?("", hasLimit)
            return
        }
        let delta = nextDate.timeIntervalSince(now)
        if delta <= 0 {
            onStatusBarTitleUpdate?("", hasLimit)
            return
        }
        let label: String
        if delta < 60 {
            label = "<1m"
        } else if delta < 3600 {
            label = "\(Int(ceil(delta / 60)))m"
        } else if delta < 24 * 3600 {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            label = f.string(from: nextDate)
        } else {
            label = ""
        }
        onStatusBarTitleUpdate?(label, hasLimit)
    }

    public func syncSleepPrevention() {
        let hasUpcomingWithin24h = activeTasks.contains { task in
            guard let next = task.nextFireDate(after: now) else { return false }
            return next.timeIntervalSince(now) <= 24 * 3600
        }
        sleepPreventor.sync(shouldPrevent: preventIdleSleep && hasUpcomingWithin24h)
        sleepAssertionActive = sleepPreventor.active
    }

    public func setPreventIdleSleep(_ enabled: Bool) {
        preventIdleSleep = enabled
        savePreferences()
        syncSleepPrevention()
    }

    public func setLanguage(_ lang: AppLanguage) {
        language = lang
        savePreferences()
    }

    private func savePreferences() {
        try? store.savePreferences(AppPreferences(preventIdleSleep: preventIdleSleep, language: language))
    }

    public func setLoginItemEnabled(_ enabled: Bool) {
        do {
            try launchd.setLoginAgentEnabled(enabled)
            loginItemEnabled = launchd.isLoginAgentEnabled()
            showBanner(enabled
                ? l10n.t("已开启登录常驻菜单栏", "Launch at login enabled")
                : l10n.t("已关闭登录常驻菜单栏", "Launch at login disabled"))
        } catch {
            showBanner(l10n.t("切换登录自启失败：\(error.localizedDescription)", "Failed to toggle login item: \(error.localizedDescription)"), isError: true)
        }
    }

    public func activateSessionInDesktop(_ session: AgentSession) {
        let ok = registry.provider(for: session.provider).openSessionInDesktop(sessionId: session.sessionId)
        if ok {
            showBanner(l10n.t("正在桌面端激活「\(session.name)」…", "Activating \"\(session.name)\" in desktop app…"))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                self?.refreshAll()
            }
        } else {
            showBanner(l10n.t("无法通过深链接打开该窗口", "Unable to open session deep link"), isError: true)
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
            showBanner(l10n.t("已保存「\(saved.title)」并同步至 launchd", "Saved \"\(saved.title)\" and synced to launchd"))
        } catch {
            showBanner(l10n.t("保存任务失败：\(error.localizedDescription)", "Failed to save task: \(error.localizedDescription)"), isError: true)
        }
    }

    public func toggleTask(_ task: ScheduledTask) {
        var updated = task
        updated.enabled.toggle()
        if updated.enabled, case .once(let date) = updated.schedule, date <= Date() {
            showBanner(l10n.t("单次时间已过期，请先编辑修改触发时间。", "One-time fire date has passed. Edit the time first."), isError: true)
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
                showBanner(updated.enabled
                    ? l10n.t("已启用「\(updated.title)」", "Enabled \"\(updated.title)\"")
                    : l10n.t("已暂停「\(updated.title)」", "Paused \"\(updated.title)\""))
            }
        } catch {
            showBanner(l10n.t("更新状态失败：\(error.localizedDescription)", "Update failed: \(error.localizedDescription)"), isError: true)
        }
    }

    public func deleteTask(_ task: ScheduledTask) {
        launchd.removeTaskAgent(label: task.launchdLabel)
        launchd.removeTaskAgent(label: task.retryLaunchdLabel)
        do {
            try store.deleteTask(id: task.id)
            tasks = store.loadTasks()
            updateMenuBarTitle()
            syncSleepPrevention()
            showBanner(l10n.t("已删除「\(task.title)」", "Deleted \"\(task.title)\""))
        } catch {
            showBanner(l10n.t("删除失败：\(error.localizedDescription)", "Delete failed: \(error.localizedDescription)"), isError: true)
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
            var cloned = oldTarget
            cloned.id = tid
            cloned.promptFileName = fn
            newTargets.append(cloned)
        }
        let nextSchedule: ScheduleKind = task.isOnce ? .once(Date().addingTimeInterval(3600)) : task.schedule
        let copy = ScheduledTask(
            id: newId,
            title: "\(task.title) (Copy)",
            enabled: false,
            schedule: nextSchedule,
            dispatchOrder: task.dispatchOrder,
            deliveryMode: task.deliveryMode,
            reopenChatGPTAfterFallback: task.reopenChatGPTAfterFallback,
            retryPolicy: task.retryPolicy,
            catchUpWindowMinutes: task.catchUpWindowMinutes,
            targets: newTargets
        )
        saveTask(copy, promptsByTargetId: prompts)
    }

    public func runTaskNow(_ task: ScheduledTask) {
        guard !runningTaskIds.contains(task.id) else { return }
        runningTaskIds.insert(task.id)
        showBanner(l10n.t("正在执行「\(task.title)」…", "Running \"\(task.title)\"…"))
        let executor = self.executor
        let taskId = task.id

        Task.detached(priority: .userInitiated) {
            do {
                let record = try executor.execute(taskId: taskId, triggeredManually: true, retryAttempt: 0)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.runningTaskIds.remove(taskId)
                    self.tasks = self.store.loadTasks()
                    self.history = self.store.loadHistory()
                    let okCount = record.targetResults.filter { $0.exitCode == 0 && !$0.hitUsageLimitAgain }.count
                    if let retryAt = record.scheduledRetryAt {
                        let f = DateFormatter(); f.dateFormat = "HH:mm"
                        self.showBanner(
                            self.l10n.t("仍命中限额，已自动安排 \(f.string(from: retryAt)) 重试", "Still rate-limited — retry scheduled at \(f.string(from: retryAt))"),
                            isError: true
                        )
                    } else {
                        self.showBanner(
                            self.l10n.t("「\(record.taskTitle)」完成：\(okCount)/\(record.targetResults.count) 成功", "\"\(record.taskTitle)\" finished: \(okCount)/\(record.targetResults.count) succeeded"),
                            isError: !record.overallSuccess
                        )
                    }
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.runningTaskIds.remove(taskId)
                    self.showBanner(self.l10n.t("执行失败：\(error.localizedDescription)", "Run failed: \(error.localizedDescription)"), isError: true)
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
            showBanner(l10n.t("已保存模板「\(template.name)」", "Saved template \"\(template.name)\""))
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    public func deleteTemplate(_ template: PromptTemplate) {
        var list = templates
        list.removeAll { $0.id == template.id }
        do {
            try store.saveTemplates(list)
            templates = list
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Quick Launch Helpers

    public func openNewTaskEditor(
        preselectedSessions: [AgentSession] = [],
        initialDate: Date? = nil,
        initialPromptText: String? = nil,
        startWithNewBlankTaskProvider: ProviderID? = nil
    ) {
        selectedSection = .tasks
        onRequestOpenDashboard?()
        editorContext = EditorDraftContext(
            editingTask: nil,
            initialSessions: preselectedSessions,
            initialDate: initialDate,
            initialPromptText: initialPromptText,
            startWithNewBlankTaskProvider: startWithNewBlankTaskProvider
        )
    }

    public func openEditTaskEditor(_ task: ScheduledTask) {
        selectedSection = .tasks
        onRequestOpenDashboard?()
        editorContext = EditorDraftContext(editingTask: task)
    }

    public func openQuickLimitResumeEditor(for limit: UsageLimitInfo) {
        let providerSessions: [AgentSession]
        if limit.provider == .codex {
            providerSessions = loadedCodexSessions.isEmpty
                ? Array(sessions.filter { $0.provider == .codex }.prefix(2))
                : loadedCodexSessions
        } else {
            providerSessions = Array(sessions.filter { $0.provider == limit.provider }.prefix(2))
        }
        openNewTaskEditor(
            preselectedSessions: providerSessions,
            initialDate: limit.recommendedResumeDate,
            initialPromptText: l10n.isChinese ? "继续" : "Continue"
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
}
