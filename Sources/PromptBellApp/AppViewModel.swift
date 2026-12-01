import Foundation
import SwiftUI
import PromptBellCore

public enum DashboardSection: String, CaseIterable, Identifiable {
    case tasks
    case quota
    case sessions
    case history
    case templates

    public var id: String { rawValue }

    public func title(_ l: L10n) -> String {
        switch self {
        case .tasks: return l.t("定时任务", "Scheduled")
        case .quota: return l.t("额度仪表台", "Quota & Usage")
        case .sessions: return l.t("AI 会话", "Sessions")
        case .history: return l.t("执行历史", "History")
        case .templates: return l.t("提示词模板", "Templates")
        }
    }

    public var icon: String {
        switch self {
        case .tasks: return "bell.badge.fill"
        case .quota: return "gauge.with.dots.needle.67percent"
        case .sessions: return "bubble.left.and.text.bubble.right"
        case .history: return "clock.arrow.circlepath"
        case .templates: return "doc.text"
        }
    }

    public var shortcutDigit: KeyEquivalent {
        switch self {
        case .tasks: return "1"
        case .quota: return "2"
        case .sessions: return "3"
        case .history: return "4"
        case .templates: return "5"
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
    @Published public var quotaSnapshots: [ProviderQuotaSnapshot] = []
    @Published public var sessions: [AgentSession] = []
    @Published public var tasks: [ScheduledTask] = []
    @Published public var history: [RunRecord] = []
    @Published public var templates: [PromptTemplate] = []

    @Published public var preventIdleSleep: Bool = true
    @Published public var sleepAssertionActive: Bool = false
    @Published public var loginItemEnabled: Bool = false
    @Published public var language: AppLanguage = .system

    @Published public var selectedSection: DashboardSection = .tasks
    @Published public var sessionProviderFilter: ProviderID? = nil
    @Published public var editorContext: EditorDraftContext?
    @Published public var runningTaskIds: Set<UUID> = []
    @Published public var bannerMessage: String?
    @Published public var bannerIsError: Bool = false
    @Published public var isRefreshing: Bool = false
    @Published public var now: Date = Date()

    public let paths = AppPaths.default
    public let store = TaskStore()
    public let registry = ProviderRegistry()
    public let quotaMonitor = QuotaMonitor()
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
        // 启动时后台重同步所有活跃定时任务与登录项，自动升级旧版 plist 并刷新 launchd 注册状态
        let initialTasks = self.tasks
        let launchdMgr = self.launchd
        let loginOn = self.loginItemEnabled
        Task.detached(priority: .utility) {
            _ = launchdMgr.resyncAllActiveAgents(tasks: initialTasks)
            if loginOn {
                try? launchdMgr.setLoginAgentEnabled(true)
            }
        }
        startTimers()
        refreshAll()
    }

    private func startTimers() {
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAll()
            }
        }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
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

    public var codexQuota: ProviderQuotaSnapshot? {
        quotaSnapshots.first { $0.provider == .codex }
    }

    public var claudeQuota: ProviderQuotaSnapshot? {
        quotaSnapshots.first { $0.provider == .claudeCode }
    }

    public var geminiQuota: ProviderQuotaSnapshot? {
        quotaSnapshots.first { $0.provider == .geminiCLI }
    }

    public var hasHighQuotaAlert: Bool {
        if primaryFutureLimit != nil { return true }
        if let rem = codexQuota?.effectivePrimaryRemainingPercent(at: now), rem <= 10 {
            return true
        }
        return false
    }

    public func refreshAll() {
        guard !isRefreshing else { return }
        isRefreshing = true
        let registry = self.registry
        let monitor = self.quotaMonitor
        let store = self.store
        let launchd = self.launchd

        Task.detached(priority: .userInitiated) {
            let nowDate = Date()
            let statuses = registry.allStatuses()
            let snapshots = monitor.collectAllSnapshots(providerStatuses: statuses, now: nowDate)
            let allSessions = registry.allSessions(limitPerProvider: 50)
            let storedTasks = store.loadTasks()
            let storedHistory = store.loadHistory()
            let storedTemplates = store.loadTemplates()
            let loginOn = launchd.isLoginAgentEnabled()

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.providerStatuses = statuses
                self.quotaSnapshots = snapshots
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
        let hasAlert = hasHighQuotaAlert
        guard let nextDate = activeTasks.first?.nextFireDate(after: now) else {
            onStatusBarTitleUpdate?("", hasAlert)
            return
        }
        let delta = nextDate.timeIntervalSince(now)
        if delta <= 0 {
            onStatusBarTitleUpdate?("", hasAlert)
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
        onStatusBarTitleUpdate?(label, hasAlert)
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

    // MARK: - Task CRUD & Quick Actions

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

    /// 一键延后单次任务（若原时间已过则以当前时间为基准）
    public func snoozeTask(_ task: ScheduledTask, byMinutes minutes: Int) {
        var updated = task
        let base: Date
        if case .once(let existing) = task.schedule, existing > Date() {
            base = existing
        } else {
            base = Date()
        }
        let newDate = base.addingTimeInterval(TimeInterval(minutes * 60))
        updated.schedule = .once(newDate)
        updated.enabled = true

        do {
            var all = store.loadTasks()
            if let idx = all.firstIndex(where: { $0.id == updated.id }) {
                all[idx] = updated
                try store.saveTasks(all)
                try launchd.syncTaskAgent(task: updated)
                tasks = all
                updateMenuBarTitle()
                syncSleepPrevention()
                let f = DateFormatter()
                f.dateFormat = "HH:mm"
                showBanner(l10n.t(
                    "已将「\(updated.title)」延后至 \(f.string(from: newDate))",
                    "Snoozed \"\(updated.title)\" to \(f.string(from: newDate))"
                ))
            }
        } catch {
            showBanner(l10n.t("延后失败：\(error.localizedDescription)", "Snooze failed: \(error.localizedDescription)"), isError: true)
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
            autoLaunchCodexDesktop: task.autoLaunchCodexDesktop,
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
            showBanner(l10n.t("已删除模板「\(template.name)」", "Deleted template \"\(template.name)\""))
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Quick Launch & Navigation Helpers

    public func jumpToSection(_ section: DashboardSection, sessionProvider: ProviderID? = nil) {
        if let sessionProvider {
            sessionProviderFilter = sessionProvider
        }
        selectedSection = section
        onRequestOpenDashboard?()
    }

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

    public func openNewTaskWithTemplate(_ template: PromptTemplate) {
        let preselected = loadedCodexSessions.isEmpty
            ? Array(sessions.prefix(1))
            : Array(loadedCodexSessions.prefix(2))
        openNewTaskEditor(
            preselectedSessions: preselected,
            initialDate: primaryFutureLimit?.recommendedResumeDate,
            initialPromptText: template.content
        )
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

    public func openQuotaAutoResumeEditor(for snapshot: ProviderQuotaSnapshot) {
        let targetDate = snapshot.recommendedResumeDate(at: now) ?? Date().addingTimeInterval(3600)
        let providerSessions: [AgentSession]
        if snapshot.provider == .codex {
            providerSessions = loadedCodexSessions.isEmpty
                ? Array(sessions.filter { $0.provider == .codex }.prefix(2))
                : loadedCodexSessions
        } else {
            providerSessions = Array(sessions.filter { $0.provider == snapshot.provider }.prefix(2))
        }
        openNewTaskEditor(
            preselectedSessions: providerSessions,
            initialDate: targetDate,
            initialPromptText: l10n.isChinese ? "继续" : "Continue"
        )
    }

    public func showBanner(_ message: String, isError: Bool = false) {
        withAnimation(DS.Motion.smooth) {
            bannerMessage = message
            bannerIsError = isError
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { [weak self] in
            if self?.bannerMessage == message {
                withAnimation(DS.Motion.smooth) {
                    self?.bannerMessage = nil
                }
            }
        }
    }
}
