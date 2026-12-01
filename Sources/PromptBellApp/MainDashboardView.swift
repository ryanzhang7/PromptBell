import SwiftUI
import AppKit
import PromptBellCore

private enum HistoryFilterMode: String, CaseIterable, Hashable {
    case all
    case success
    case failed
}

public struct MainDashboardView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var sessionSearchText = ""
    @State private var onlyLoadedCodex = false
    @State private var selectedSessionIdsForBatch: Set<String> = []
    @State private var historyFilter: HistoryFilterMode = .all
    @State private var selectedHistoryId: UUID?
    @State private var selectedLogContent: String = ""
    @State private var templateSearchText = ""
    @State private var editingTemplate: PromptTemplate?
    @State private var showingNewTemplateSheet = false

    // 防误触二次确认弹窗状态
    @State private var pendingRunTask: ScheduledTask?
    @State private var pendingDeleteTask: ScheduledTask?
    @State private var pendingDeleteTemplate: PromptTemplate?

    private var l: L10n { viewModel.l10n }

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            ZStack(alignment: .bottom) {
                detailContent
                    .id(viewModel.selectedSection)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .opacity.combined(with: .offset(y: 6)),
                                removal: .opacity
                            )
                    )
                    .animation(DS.Motion.smooth, value: viewModel.selectedSection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let banner = viewModel.bannerMessage {
                    FloatingToastView(
                        message: banner,
                        isError: viewModel.bannerIsError,
                        onDismiss: {
                            withAnimation(DS.Motion.smooth) { viewModel.bannerMessage = nil }
                        }
                    )
                    .padding(.bottom, 18)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .move(edge: .bottom).combined(with: .opacity)
                    )
                    .zIndex(99)
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .sheet(item: $viewModel.editorContext) { ctx in
            TaskEditorSheet(viewModel: viewModel, context: ctx)
        }
        .sheet(item: $editingTemplate) { tpl in
            TemplateEditorSheet(
                l: l,
                template: tpl,
                onSave: { updated in viewModel.saveTemplate(updated) }
            )
        }
        .sheet(isPresented: $showingNewTemplateSheet) {
            TemplateEditorSheet(
                l: l,
                template: PromptTemplate(name: "", content: ""),
                onSave: { created in viewModel.saveTemplate(created) }
            )
        }
        .alert(
            l.t("确认立即发送？", "Run Task Now?"),
            isPresented: Binding(
                get: { pendingRunTask != nil },
                set: { if !$0 { pendingRunTask = nil } }
            ),
            presenting: pendingRunTask
        ) { task in
            Button(l.t("取消", "Cancel"), role: .cancel) {}
            Button(l.t("确认立即发送", "Send Now")) {
                viewModel.runTaskNow(task)
            }
        } message: { task in
            let names = task.targets.prefix(3).map(\.threadName).joined(separator: "、")
            let suffix = task.targets.count > 3 ? l.t(" 等 \(task.targets.count) 个目标", " +\(task.targets.count - 3) more") : ""
            Text(l.t(
                "将立即向「\(names)\(suffix)」发送任务提示词，是否继续？",
                "This will immediately dispatch prompts to \"\(names)\(suffix)\". Continue?"
            ))
        }
        .alert(
            l.t("确认删除定时任务？", "Delete Scheduled Task?"),
            isPresented: Binding(
                get: { pendingDeleteTask != nil },
                set: { if !$0 { pendingDeleteTask = nil } }
            ),
            presenting: pendingDeleteTask
        ) { task in
            Button(l.t("取消", "Cancel"), role: .cancel) {}
            Button(l.t("删除", "Delete"), role: .destructive) {
                viewModel.deleteTask(task)
            }
        } message: { task in
            Text(l.t(
                "删除「\(task.title)」后，对应的系统 launchd 定时任务也会被移除，且无法撤销。",
                "Deleting \"\(task.title)\" also unregisters its macOS launchd schedule. This cannot be undone."
            ))
        }
        .alert(
            l.t("确认删除提示词模板？", "Delete Prompt Template?"),
            isPresented: Binding(
                get: { pendingDeleteTemplate != nil },
                set: { if !$0 { pendingDeleteTemplate = nil } }
            ),
            presenting: pendingDeleteTemplate
        ) { tpl in
            Button(l.t("取消", "Cancel"), role: .cancel) {}
            Button(l.t("删除", "Delete"), role: .destructive) {
                viewModel.deleteTemplate(tpl)
            }
        } message: { tpl in
            Text(l.t("将永久删除模板「\(tpl.name)」。", "Template \"\(tpl.name)\" will be permanently removed."))
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.accentColor, Color.accentColor.opacity(0.72)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 28, height: 28)
                    Image(systemName: viewModel.hasHighQuotaAlert ? "bell.badge.fill" : "bell.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("PromptBell")
                        .font(.subheadline.weight(.bold))
                    Text(l.t("AI 定时续跑与额度守卫", "AI Scheduler & Quota"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)

            List(DashboardSection.allCases, selection: Binding(
                get: { viewModel.selectedSection },
                set: { newVal in
                    withAnimation(DS.Motion.smooth) {
                        viewModel.selectedSection = newVal
                    }
                }
            )) { section in
                let isSelected = viewModel.selectedSection == section
                HStack(spacing: 8) {
                    Label(section.title(l), systemImage: section.icon)
                        .font(.subheadline)
                    Spacer()
                    sidebarBadge(for: section, isSelected: isSelected)
                }
                .padding(.vertical, 2)
                .tag(section)
            }
            .listStyle(.sidebar)

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    PulsingStatusDot(
                        color: viewModel.sleepAssertionActive ? .blue : .secondary.opacity(0.45),
                        isActive: viewModel.sleepAssertionActive,
                        size: 6.5
                    )
                    VStack(alignment: .leading, spacing: 1) {
                        Text(l.t("防空闲休眠", "Prevent Idle Sleep"))
                            .font(.caption.weight(.medium))
                        Text(viewModel.sleepAssertionActive
                            ? l.t("守护中", "Active")
                            : l.t("待机自动释放", "Auto idle"))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { viewModel.preventIdleSleep },
                        set: { viewModel.setPreventIdleSleep($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }

                HStack(spacing: 8) {
                    Image(systemName: "menubar.arrow.up.rectangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 11)
                    Text(l.t("登录常驻菜单栏", "Launch at Login"))
                        .font(.caption.weight(.medium))
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { viewModel.loginItemEnabled },
                        set: { viewModel.setLoginItemEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }

                HStack(spacing: 8) {
                    Text(l.t("语言", "Lang"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    SlidingSegmentedControl(
                        options: [AppLanguage.system, .zhHans, .english],
                        selection: Binding(
                            get: { viewModel.language },
                            set: { viewModel.setLanguage($0) }
                        )
                    ) { lang in
                        switch lang {
                        case .system: return l.t("自动", "Auto")
                        case .zhHans: return "中"
                        case .english: return "EN"
                        }
                    }
                }
            }
            .padding(12)
        }
        .navigationSplitViewColumnWidth(min: 224, ideal: 244, max: 274)
    }

    @ViewBuilder
    private func sidebarBadge(for section: DashboardSection, isSelected: Bool) -> some View {
        switch section {
        case .tasks:
            if !viewModel.activeTasks.isEmpty {
                Text("\(viewModel.activeTasks.count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .contentTransition(.numericText())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        isSelected ? Color.white.opacity(0.24) : Color.accentColor.opacity(0.18),
                        in: Capsule()
                    )
                    .foregroundStyle(isSelected ? Color.white : Color.accentColor)
            }
        case .quota:
            if let rem = viewModel.codexQuota?.effectivePrimaryRemainingPercent(at: viewModel.now) {
                let col = DS.remainingQuotaColor(for: rem)
                Text("\(Int(round(rem)))%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .contentTransition(.numericText())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        isSelected ? Color.white.opacity(0.24) : col.opacity(0.18),
                        in: Capsule()
                    )
                    .foregroundStyle(isSelected ? Color.white : col)
            }
        case .sessions:
            if !viewModel.sessions.isEmpty {
                Text("\(viewModel.sessions.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(isSelected ? Color.white.opacity(0.9) : .secondary)
            }
        case .history, .templates:
            EmptyView()
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch viewModel.selectedSection {
        case .tasks: tasksView
        case .quota: QuotaDashboardView(viewModel: viewModel)
        case .sessions: sessionsView
        case .history: historyView
        case .templates: templatesView
        }
    }

    // MARK: - Tasks Page

    private var tasksView: some View {
        VStack(spacing: 0) {
            pageHeader(
                title: l.t("定时任务", "Scheduled Tasks"),
                subtitle: l.t(
                    "支持 Codex / Claude Code / Gemini CLI / 自定义命令 · 原生 launchd 锁屏照常触发",
                    "Codex, Claude Code, Gemini CLI & Custom CLI via native macOS launchd — works while locked"
                )
            ) {
                Button { viewModel.refreshAll() } label: {
                    HStack(spacing: 5) {
                        RotatingRefreshIcon(isRefreshing: viewModel.isRefreshing)
                        Text(l.t("刷新", "Refresh"))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .fixedSize()

                Menu {
                    Button(l.t("续跑已有 AI 会话", "Resume Existing Session(s)")) {
                        viewModel.openNewTaskEditor()
                    }
                    Divider()
                    Button(l.t("新建 Codex 定时任务", "New Codex Task")) {
                        viewModel.openNewTaskEditor(startWithNewBlankTaskProvider: .codex)
                    }
                    Button(l.t("新建 Claude Code 定时任务", "New Claude Code Task")) {
                        viewModel.openNewTaskEditor(startWithNewBlankTaskProvider: .claudeCode)
                    }
                    Button(l.t("新建 Gemini CLI 定时任务", "New Gemini CLI Task")) {
                        viewModel.openNewTaskEditor(startWithNewBlankTaskProvider: .geminiCLI)
                    }
                    Button(l.t("新建自定义命令任务", "New Custom CLI Task")) {
                        viewModel.openNewTaskEditor(startWithNewBlankTaskProvider: .customCommand)
                    }
                } label: {
                    Label(l.t("新建任务", "New Task"), systemImage: "plus")
                } primaryAction: {
                    viewModel.openNewTaskEditor()
                }
                .buttonStyle(.borderedProminent)
                .fixedSize()
            }

            Divider().opacity(0.6)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    overviewMetricsStrip
                        .staggeredAppear(index: 0)

                    ForEach(viewModel.activeUsageLimits, id: \.provider) { limit in
                        dashboardUsageLimitBanner(limit)
                            .staggeredAppear(index: 1)
                    }

                    if viewModel.tasks.isEmpty {
                        EmptyStateCard(
                            icon: "bell.badge",
                            title: l.t("还没有配置定时任务", "No scheduled tasks yet"),
                            subtitle: l.t(
                                "支持定时向 Codex / Claude Code / Gemini CLI 已有会话发送「继续」或长提示词，也支持新建定时巡检与开发任务。",
                                "Schedule resume prompts or brand-new tasks across Codex, Claude Code, Gemini CLI, or custom CLIs."
                            )
                        ) {
                            Button {
                                viewModel.openNewTaskEditor()
                            } label: {
                                Label(l.t("创建第一个定时任务", "Create First Task"), systemImage: "plus")
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    } else {
                        if !viewModel.activeTasks.isEmpty {
                            sectionTitle(
                                l.t("等待触发", "Upcoming"),
                                count: viewModel.activeTasks.count,
                                accent: .blue
                            )
                            ForEach(Array(viewModel.activeTasks.enumerated()), id: \.element.id) { idx, task in
                                taskCard(task)
                                    .staggeredAppear(index: idx + 1)
                            }
                        }

                        if !viewModel.inactiveTasks.isEmpty {
                            sectionTitle(
                                l.t("已暂停或已完成", "Paused or Completed"),
                                count: viewModel.inactiveTasks.count,
                                accent: .secondary
                            )
                            ForEach(Array(viewModel.inactiveTasks.enumerated()), id: \.element.id) { idx, task in
                                taskCard(task)
                                    .staggeredAppear(index: idx + 2)
                            }
                        }
                    }
                }
                .padding(22)
            }
        }
    }

    /// 顶部三张严格等高的 KPI 概览卡片
    private var overviewMetricsStrip: some View {
        let nextTask = viewModel.activeTasks.first
        let nextDate = nextTask?.nextFireDate(after: viewModel.now)
        let codexSnap = viewModel.codexQuota
        let codexRem = codexSnap?.effectivePrimaryRemainingPercent(at: viewModel.now)
        let kpiHeight: CGFloat = 62

        return HStack(spacing: 12) {
            // KPI 1: 下一次触发
            ElevatedCard(cornerRadius: DS.Radius.card, padding: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 38, height: 38)
                        Image(systemName: "bell.badge.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(l.t("下一次触发", "Next Trigger"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let nextDate {
                            Text(l.compactCountdown(nextDate, now: viewModel.now))
                                .font(.title3.weight(.bold).monospacedDigit())
                                .contentTransition(.numericText())
                                .lineLimit(1)
                            Text(l.friendlyDateTime(nextDate, now: viewModel.now))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        } else {
                            Text(l.t("暂无排队", "None"))
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text(l.t("按 ⌘N 快速新建", "Press ⌘N to create"))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: kpiHeight, maxHeight: kpiHeight, alignment: .leading)
            }
            .frame(maxWidth: .infinity)
            .onTapGesture {
                if let nextTask { viewModel.openEditTaskEditor(nextTask) }
                else { viewModel.openNewTaskEditor() }
            }

            // KPI 2: Codex 5h 剩余额度
            ElevatedCard(
                cornerRadius: DS.Radius.card,
                padding: 14,
                accentTint: (codexRem ?? 100) <= 15 ? .orange : nil
            ) {
                HStack(spacing: 12) {
                    let color = codexRem.map { DS.remainingQuotaColor(for: $0) } ?? ProviderID.codex.brandColor
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(color.opacity(0.14))
                            .frame(width: 38, height: 38)
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(color)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Text(l.t("Codex 5h 剩余", "Codex 5h Left"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if let rem = codexRem {
                                Text("\(Int(round(rem)))%")
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                                    .foregroundStyle(color)
                                    .contentTransition(.numericText())
                                    .lineLimit(1)
                            }
                        }
                        if let rem = codexRem {
                            QuotaProgressBar(remainingPercent: rem, height: 6)
                            if let reset = codexSnap?.effectivePrimaryResetDate(at: viewModel.now) {
                                Text(l.t("\(Self.hhmm(reset)) 重置 · 点击看仪表台", "Resets \(Self.hhmm(reset)) · Telemetry"))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            } else {
                                Text(l.t("点击查看详细仪表台", "Open Quota Telemetry"))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        } else {
                            Text(l.t("查看仪表台", "Open Telemetry"))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(l.t("纯本地只读统计", "Local read-only"))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: kpiHeight, maxHeight: kpiHeight, alignment: .leading)
            }
            .frame(maxWidth: .infinity)
            .onTapGesture {
                withAnimation(DS.Motion.smooth) { viewModel.selectedSection = .quota }
            }

            // KPI 3: 本机 AI 会话
            ElevatedCard(cornerRadius: DS.Radius.card, padding: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.green.opacity(0.14))
                            .frame(width: 38, height: 38)
                        Image(systemName: "bubble.left.and.text.bubble.right.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.green)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(l.t("本机 AI 会话", "Local AI Sessions"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("\(viewModel.sessions.count)")
                            .font(.title3.weight(.bold).monospacedDigit())
                            .contentTransition(.numericText())
                            .lineLimit(1)
                        Text(l.t("桌面已加载 \(viewModel.loadedCodexSessions.count) 个", "\(viewModel.loadedCodexSessions.count) desktop active"))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: kpiHeight, maxHeight: kpiHeight, alignment: .leading)
            }
            .frame(maxWidth: .infinity)
            .onTapGesture {
                withAnimation(DS.Motion.smooth) { viewModel.selectedSection = .sessions }
            }
        }
    }

    private func dashboardUsageLimitBanner(_ limit: UsageLimitInfo) -> some View {
        let resetStr = Self.hhmm(limit.resetAt)
        let recStr = Self.hhmm(limit.recommendedResumeDate)
        return ElevatedCard(cornerRadius: DS.Radius.card, padding: 15, accentTint: .orange, hoverLift: false) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Color.orange.opacity(0.16))
                        .frame(width: 40, height: 40)
                    Image(systemName: "hourglass.bottomhalf.filled")
                        .font(.title3)
                        .foregroundStyle(.orange)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        PulsingStatusDot(color: .orange, isActive: true, size: 7)
                        Text(l.t(
                            "检测到 \(limit.provider.displayName) 限额将于 \(resetStr) 重置（\(l.countdown(limit.resetAt, now: viewModel.now))）",
                            "\(limit.provider.displayName) usage limit resets at \(resetStr) (\(l.countdown(limit.resetAt, now: viewModel.now)))"
                        ))
                        .font(.headline.monospacedDigit())
                        .contentTransition(.numericText())
                    }
                    Text(l.t(
                        "推荐一键创建 \(recStr) 自动续跑任务（预选活跃窗口并启用限额未解封自动退避重试）。",
                        "Schedule a \(recStr) resume task with auto-backoff retry if the window lifts slightly late."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 10)
                Button(l.t("\(recStr) 一键定时「继续」", "Schedule at \(recStr)")) {
                    viewModel.openQuickLimitResumeEditor(for: limit)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .fixedSize()
            }
        }
    }

    private func taskCard(_ task: ScheduledTask) -> some View {
        let loadedSet = Set(viewModel.loadedCodexSessions.map(\.sessionId))
        let nextDate = task.nextFireDate(after: viewModel.now)
        let isRunning = viewModel.runningTaskIds.contains(task.id)
        let isActive = task.enabled && nextDate != nil

        return ElevatedCard(cornerRadius: DS.Radius.card, padding: 15) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 14) {
                    // 左侧大号时间锚点胶囊
                    VStack(spacing: 2) {
                        if let nextDate {
                            Text(Self.hhmm(nextDate))
                                .font(.system(size: 19, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(Color.accentColor)
                            Text(l.compactCountdown(nextDate, now: viewModel.now))
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                        } else {
                            Image(systemName: task.enabled ? "clock.badge.exclamationmark" : "pause.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text(task.enabled ? l.t("已过期", "Expired") : l.t("已暂停", "Paused"))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .frame(width: 76, height: 52)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isActive ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.05))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(isActive ? Color.accentColor.opacity(0.24) : Color.clear, lineWidth: 1)
                    )
                    .fixedSize()

                    // 中间标题与规则元信息（彻底避免相互挤压）
                    VStack(alignment: .leading, spacing: 6) {
                        Text(task.title)
                            .font(.headline)
                            .lineLimit(1)
                            .layoutPriority(1)

                        HStack(spacing: 7) {
                            ForEach(task.involvedProviders) { p in
                                StatusPill(p.displayName, color: p.brandColor)
                            }
                            if task.retryPolicy.enabled {
                                StatusPill(l.t("退避重试", "Auto-Retry"), color: .orange, icon: "arrow.triangle.2.circlepath")
                            }
                            Label(l.scheduleDisplay(task.schedule), systemImage: "calendar.badge.clock")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text("·").foregroundStyle(.tertiary)
                            Text(l.dispatchOrderDisplay(task.dispatchOrder))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // 右侧整齐统一操作组（单行、零折行、无丑陋下拉小箭头）
                    HStack(spacing: 4) {
                        if isRunning {
                            ProgressView().controlSize(.small).padding(.horizontal, 8)
                        } else {
                            Button {
                                pendingRunTask = task
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 10, weight: .bold))
                                    Text(l.t("立即执行", "Run"))
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(PressScaleButtonStyle())
                            .fixedSize()
                            .help(l.t("立即执行（含确认弹窗防误触）", "Run Now (with confirmation)"))
                        }

                        if task.isOnce {
                            HoverMenuIconButton(
                                systemImage: "zzz",
                                tint: .secondary,
                                helpText: l.t("一键延后", "Snooze"),
                                size: 28
                            ) {
                                Button(l.t("延后 15 分钟", "Snooze +15m")) { viewModel.snoozeTask(task, byMinutes: 15) }
                                Button(l.t("延后 30 分钟", "Snooze +30m")) { viewModel.snoozeTask(task, byMinutes: 30) }
                                Button(l.t("延后 1 小时", "Snooze +1h")) { viewModel.snoozeTask(task, byMinutes: 60) }
                            }
                        }

                        HoverIconButton(
                            systemImage: "pencil",
                            tint: .secondary,
                            helpText: l.t("编辑任务（也可双击卡片）", "Edit Task (or double-click)"),
                            size: 28
                        ) {
                            viewModel.openEditTaskEditor(task)
                        }

                        HoverIconButton(
                            systemImage: task.enabled ? "pause.circle" : "play.circle",
                            tint: task.enabled ? .secondary : .green,
                            helpText: task.enabled ? l.t("暂停", "Pause") : l.t("启用", "Enable"),
                            size: 28
                        ) {
                            viewModel.toggleTask(task)
                        }

                        HoverMenuIconButton(
                            systemImage: "ellipsis.circle",
                            tint: .secondary,
                            helpText: l.t("更多操作", "More"),
                            size: 28
                        ) {
                            Button(l.t("复制为新任务", "Duplicate")) { viewModel.duplicateTask(task) }
                            Divider()
                            Button(l.t("删除任务", "Delete"), role: .destructive) { pendingDeleteTask = task }
                        }
                    }
                    .fixedSize()
                }

                // 内嵌目标列表槽
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(task.targets) { target in
                        let isLoaded = loadedSet.contains(target.threadId)
                        HStack(alignment: .center, spacing: 8) {
                            Circle()
                                .fill(target.provider == .codex && target.kind == .existingSession
                                    ? (isLoaded ? Color.green : Color.orange)
                                    : target.provider.brandColor)
                                .frame(width: 7, height: 7)
                            Text(target.provider.displayName)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(target.provider.brandColor)
                                .frame(width: 74, alignment: .leading)
                            Text(target.threadName)
                                .font(.caption.weight(.semibold))
                                .frame(minWidth: 110, alignment: .leading)
                                .lineLimit(1)
                            Text(target.promptPreview)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            if target.provider == .codex && target.kind == .existingSession && !isLoaded {
                                Button(l.t("激活桌面窗口", "Open in Desktop")) {
                                    _ = viewModel.registry.codex.openSessionInDesktop(sessionId: target.threadId)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { viewModel.refreshAll() }
                                }
                                .controlSize(.mini)
                                .fixedSize()
                            }
                        }
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.inner, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.03))
                )
            }
        }
        .onTapGesture(count: 2) {
            viewModel.openEditTaskEditor(task)
        }
        .contextMenu {
            Button(l.t("立即执行…", "Run Now…")) { pendingRunTask = task }
            Button(l.t("编辑任务", "Edit Task")) { viewModel.openEditTaskEditor(task) }
            if task.isOnce {
                Menu(l.t("一键延后", "Snooze")) {
                    Button(l.t("+15 分钟", "+15 min")) { viewModel.snoozeTask(task, byMinutes: 15) }
                    Button(l.t("+30 分钟", "+30 min")) { viewModel.snoozeTask(task, byMinutes: 30) }
                    Button(l.t("+1 小时", "+1 hour")) { viewModel.snoozeTask(task, byMinutes: 60) }
                }
            }
            Button(task.enabled ? l.t("暂停", "Pause") : l.t("启用", "Enable")) { viewModel.toggleTask(task) }
            Button(l.t("复制为新任务", "Duplicate")) { viewModel.duplicateTask(task) }
            Divider()
            Button(l.t("删除任务…", "Delete…"), role: .destructive) { pendingDeleteTask = task }
        }
    }

    // MARK: - Sessions Page

    private var filteredSessions: [AgentSession] {
        viewModel.sessions.filter { s in
            if let f = viewModel.sessionProviderFilter, s.provider != f { return false }
            if onlyLoadedCodex && !s.isLoadedInDesktop { return false }
            let q = sessionSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return s.name.lowercased().contains(q)
                || s.cwd.lowercased().contains(q)
                || s.sessionId.lowercased().contains(q)
        }
    }

    private var sessionsView: some View {
        let filterOptions: [ProviderID?] = [nil, .codex, .claudeCode, .geminiCLI]

        return ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                pageHeader(
                    title: l.t("AI 会话列表", "AI Sessions"),
                    subtitle: l.t("统一只读发现本机 Codex / Claude Code / Gemini CLI 会话 · 支持多选批量定时与右键快捷操作", "Read-only discovery across Codex, Claude Code & Gemini CLI — multi-select or right-click")
                ) {
                    Button { viewModel.refreshAll() } label: {
                        HStack(spacing: 5) {
                            RotatingRefreshIcon(isRefreshing: viewModel.isRefreshing)
                            Text(l.t("刷新", "Refresh"))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .fixedSize()
                }

                Divider().opacity(0.6)

                // 筛选栏：短标签分段器永不折行，搜索框自由伸展
                HStack(spacing: 12) {
                    SlidingSegmentedControl(
                        options: filterOptions,
                        selection: $viewModel.sessionProviderFilter,
                        badgeCount: { opt in
                            if let p = opt {
                                return viewModel.sessions.filter { $0.provider == p }.count
                            }
                            return viewModel.sessions.count
                        }
                    ) { opt in
                        switch opt {
                        case .none: return l.t("全部", "All")
                        case .some(.codex): return "Codex"
                        case .some(.claudeCode): return "Claude"
                        case .some(.geminiCLI): return "Gemini"
                        case .some(.customCommand): return "CLI"
                        }
                    }

                    TextField(l.t("搜索标题、工作目录或 ID…", "Search title, path, or ID…"), text: $sessionSearchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 150)

                    Toggle(l.t("仅已加载", "Loaded"), isOn: $onlyLoadedCodex)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .fixedSize()
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 10)

                if filteredSessions.isEmpty {
                    EmptyStateCard(
                        icon: "magnifyingglass",
                        title: l.t("没有匹配的 AI 会话", "No matching sessions"),
                        subtitle: l.t("尝试清空搜索词或切换引擎筛选，也可以直接新建空白定时任务。", "Try clearing search filters or create a brand-new scheduled task.")
                    )
                    .frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(Array(filteredSessions.enumerated()), id: \.element.id) { idx, session in
                                sessionRowCard(session)
                                    .staggeredAppear(index: min(idx, 10))
                            }
                        }
                        .padding(.horizontal, 22)
                        .padding(.top, 4)
                        .padding(.bottom, selectedSessionIdsForBatch.isEmpty ? 22 : 84)
                    }
                }
            }

            // 悬浮批量操作栏
            if !selectedSessionIdsForBatch.isEmpty {
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                    Text(l.t("已勾选 \(selectedSessionIdsForBatch.count) 个会话", "\(selectedSessionIdsForBatch.count) session(s) selected"))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .contentTransition(.numericText())

                    Divider().frame(height: 16)

                    Button(l.t("清空", "Clear")) {
                        withAnimation(DS.Motion.snappy) { selectedSessionIdsForBatch.removeAll() }
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)

                    Button {
                        let chosen = viewModel.sessions.filter { selectedSessionIdsForBatch.contains($0.id) }
                        viewModel.openNewTaskEditor(preselectedSessions: chosen)
                        withAnimation(DS.Motion.snappy) { selectedSessionIdsForBatch.removeAll() }
                    } label: {
                        Label(l.t("一键创建批量定时任务", "Schedule Selected"), systemImage: "bell.badge.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 1))
                .shadow(color: .black.opacity(0.20), radius: 16, x: 0, y: 6)
                .padding(.bottom, viewModel.bannerMessage == nil ? 20 : 66)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .move(edge: .bottom).combined(with: .opacity)
                )
            }
        }
        .animation(DS.Motion.smooth, value: selectedSessionIdsForBatch.isEmpty)
    }

    private func sessionRowCard(_ session: AgentSession) -> some View {
        let isSelected = selectedSessionIdsForBatch.contains(session.id)
        return ElevatedCard(
            cornerRadius: 11,
            padding: 11,
            accentTint: isSelected ? Color.accentColor : nil,
            hoverLift: false
        ) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(DS.Motion.snappy) {
                        if isSelected { selectedSessionIdsForBatch.remove(session.id) }
                        else { selectedSessionIdsForBatch.insert(session.id) }
                    }
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary.opacity(0.6))
                }
                .buttonStyle(.plain)

                StatusPill(session.provider.displayName, color: session.provider.brandColor)
                    .frame(width: 82, alignment: .leading)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if session.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(session.name)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .layoutPriority(1)
                        if session.provider == .codex {
                            StatusPill(
                                session.isLoadedInDesktop ? l.t("已加载", "Loaded") : l.t("未加载", "Unloaded"),
                                color: session.isLoadedInDesktop ? .green : .orange
                            )
                        }
                        if let tok = session.formattedTokens {
                            StatusPill(tok, color: (session.estimatedTokens ?? 0) > 120_000 ? .orange : .secondary)
                        }
                    }

                    HStack(spacing: 10) {
                        Text(session.shortCwd)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if !session.model.isEmpty {
                            Text(session.model)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        Text(Self.fullDate(session.updatedAt))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    if session.provider == .codex && !session.isLoadedInDesktop {
                        Button(l.t("激活", "Open")) {
                            viewModel.activateSessionInDesktop(session)
                        }
                        .controlSize(.small)
                        .fixedSize()
                    }

                    Button {
                        viewModel.openNewTaskEditor(preselectedSessions: [session])
                    } label: {
                        Label(l.t("定时发送", "Schedule"), systemImage: "bell.badge")
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .fixedSize()
                }
            }
        }
        .contextMenu {
            Button(l.t("为此会话新建定时任务", "Schedule Prompt")) {
                viewModel.openNewTaskEditor(preselectedSessions: [session])
            }
            if session.provider == .codex {
                Button(l.t("在桌面端激活窗口", "Activate in Codex Desktop")) {
                    viewModel.activateSessionInDesktop(session)
                }
            }
            Divider()
            Button(l.t("在 Finder 打开工作目录", "Reveal Working Folder")) {
                NSWorkspace.shared.open(URL(fileURLWithPath: session.cwd))
            }
            Button(l.t("复制 Session ID", "Copy Session ID")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(session.sessionId, forType: .string)
                viewModel.showBanner(l.t("已复制 Session ID", "Copied session ID"))
            }
        }
    }

    // MARK: - History Page

    private var filteredHistory: [RunRecord] {
        switch historyFilter {
        case .all: return viewModel.history
        case .success: return viewModel.history.filter(\.overallSuccess)
        case .failed: return viewModel.history.filter { !$0.overallSuccess }
        }
    }

    private var historyView: some View {
        VStack(spacing: 0) {
            pageHeader(
                title: l.t("执行历史", "Run History"),
                subtitle: l.t("查看每次触发的 Provider、返回码、限额退避重试与高亮日志", "Inspect delivery method, exit codes, backoff retries, and syntax-tinted logs")
            ) {
                SlidingSegmentedControl(
                    options: HistoryFilterMode.allCases,
                    selection: $historyFilter
                ) { mode in
                    switch mode {
                    case .all: return l.t("全部", "All")
                    case .success: return l.t("成功", "OK")
                    case .failed: return l.t("异常/重试", "Issues")
                    }
                }

                Button { NSWorkspace.shared.open(viewModel.paths.logsDirectory) } label: {
                    Label(l.t("日志目录", "Logs"), systemImage: "folder")
                }
                .fixedSize()

                Button { viewModel.refreshAll() } label: {
                    RotatingRefreshIcon(isRefreshing: viewModel.isRefreshing)
                }
            }

            Divider().opacity(0.6)

            if filteredHistory.isEmpty {
                EmptyStateCard(
                    icon: "clock.arrow.circlepath",
                    title: l.t("暂无匹配的执行记录", "No matching run history"),
                    subtitle: l.t("定时任务触发后，所有返回码、消费确认与原始日志都会自动留档在这里。", "Execution status, confirmations, and full logs appear here after tasks run.")
                )
                .frame(maxHeight: .infinity)
            } else {
                HSplitView {
                    List(filteredHistory, selection: $selectedHistoryId) { record in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Image(systemName: record.overallSuccess
                                    ? "checkmark.circle.fill"
                                    : (record.scheduledRetryAt != nil ? "arrow.clockwise.circle.fill" : "xmark.circle.fill"))
                                    .foregroundStyle(record.overallSuccess ? .green : (record.scheduledRetryAt != nil ? .orange : .red))
                                Text(record.taskTitle)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Spacer()
                            }
                            HStack {
                                Text(Self.fullDate(record.startedAt))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                if record.retryAttempt > 0 {
                                    Text("R\(record.retryAttempt)")
                                        .font(.caption2.monospaced().weight(.semibold))
                                        .foregroundStyle(.orange)
                                }
                                Spacer()
                                let ok = record.targetResults.filter { $0.exitCode == 0 && !$0.hitUsageLimitAgain }.count
                                Text("\(ok)/\(record.targetResults.count)")
                                    .font(.caption2.monospacedDigit().weight(.medium))
                                    .foregroundStyle(ok == record.targetResults.count ? .green : .orange)
                            }
                        }
                        .padding(.vertical, 4)
                        .tag(record.id)
                    }
                    .frame(minWidth: 250, idealWidth: 280, maxWidth: 340)
                    .onChange(of: selectedHistoryId) { _, newId in loadLogForRecord(id: newId) }
                    .onAppear {
                        if selectedHistoryId == nil, let first = filteredHistory.first {
                            selectedHistoryId = first.id
                            loadLogForRecord(id: first.id)
                        }
                    }

                    if let record = filteredHistory.first(where: { $0.id == selectedHistoryId }) ?? filteredHistory.first {
                        historyDetailPane(record)
                    }
                }
            }
        }
    }

    private func historyDetailPane(_ record: RunRecord) -> some View {
        let linkedTask = viewModel.tasks.first { $0.id == record.taskId }

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(record.taskTitle)
                                .font(.title3.weight(.semibold))
                            if record.retryAttempt > 0 {
                                StatusPill(l.t("第 \(record.retryAttempt) 次重试", "Retry #\(record.retryAttempt)"), color: .orange)
                            }
                        }
                        Text("\(Self.fullDate(record.startedAt)) → \(Self.hhmmss(record.finishedAt))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if let retryAt = record.scheduledRetryAt {
                            Text(l.t("已自动安排退避重试：\(Self.fullDate(retryAt))", "Auto backoff retry scheduled at \(Self.fullDate(retryAt))"))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.orange)
                        }
                    }
                    Spacer()

                    if let linkedTask {
                        Button {
                            pendingRunTask = linkedTask
                        } label: {
                            Label(l.t("再次执行", "Run Again"), systemImage: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .fixedSize()
                    }

                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.logPath)])
                    } label: {
                        Label(l.t("在 Finder 显示", "Reveal"), systemImage: "doc.text.magnifyingglass")
                    }
                    .controlSize(.small)
                    .fixedSize()
                }

                VStack(alignment: .leading, spacing: 8) {
                    ForEach(record.targetResults) { res in
                        ElevatedCard(cornerRadius: 10, padding: 11, hoverLift: false) {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    Image(systemName: (res.exitCode == 0 && !res.hitUsageLimitAgain) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .foregroundStyle((res.exitCode == 0 && !res.hitUsageLimitAgain) ? .green : (res.hitUsageLimitAgain ? .orange : .red))
                                    StatusPill(res.provider.displayName, color: res.provider.brandColor)
                                    Text(res.threadName)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    StatusPill(res.method, color: .secondary)
                                    StatusPill("RC=\(res.exitCode)", color: res.exitCode == 0 ? .green : .red)
                                    if res.hitUsageLimitAgain {
                                        StatusPill(l.t("仍命中限额", "Still Limited"), color: .orange)
                                    } else if res.consumedConfirmed {
                                        StatusPill(l.t("已确认", "Confirmed"), color: .green)
                                    }
                                    Spacer()
                                    Button(l.t("看输出", "Output")) {
                                        selectedLogContent = (try? String(contentsOfFile: res.logPath, encoding: .utf8)) ?? ""
                                    }
                                    .controlSize(.mini)
                                    .fixedSize()
                                }
                                Text(res.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                HStack {
                    Text(l.t("日志原文", "Log Output"))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button(l.t("复制全文", "Copy")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(selectedLogContent, forType: .string)
                        viewModel.showBanner(l.t("已复制日志内容", "Copied log output"))
                    }
                    .controlSize(.mini)
                    Button(l.t("查看主日志", "Main Log")) {
                        selectedLogContent = (try? String(contentsOfFile: record.logPath, encoding: .utf8)) ?? ""
                    }
                    .controlSize(.mini)
                }

                highlightedLogView(selectedLogContent.isEmpty ? "(empty)" : selectedLogContent)
            }
            .padding(20)
        }
    }

    private func highlightedLogView(_ text: String) -> some View {
        let lines = text.components(separatedBy: .newlines)
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : line)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(logLineColor(line))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func logLineColor(_ line: String) -> Color {
        let low = line.lowercased()
        if low.contains("error") || low.contains("failed") || low.contains("失败") || (low.contains("rc=") && !low.contains("rc=0")) {
            return .red
        }
        if low.contains("limit") || low.contains("retry") || low.contains("限额") || low.contains("重试") || low.contains("warn") {
            return .orange
        }
        if low.contains("rc=0") || low.contains("confirmed") || low.contains("完成") || low.contains("已确认") || low.contains("成功") {
            return .green
        }
        return .primary
    }

    private func loadLogForRecord(id: UUID?) {
        guard let id, let rec = viewModel.history.first(where: { $0.id == id }) else {
            selectedLogContent = ""
            return
        }
        selectedLogContent = (try? String(contentsOfFile: rec.logPath, encoding: .utf8)) ?? ""
    }

    // MARK: - Templates Page

    private var filteredTemplates: [PromptTemplate] {
        let q = templateSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return viewModel.templates }
        return viewModel.templates.filter {
            $0.name.lowercased().contains(q) || $0.content.lowercased().contains(q)
        }
    }

    private var templatesView: some View {
        VStack(spacing: 0) {
            pageHeader(
                title: l.t("常用提示词模板", "Prompt Templates"),
                subtitle: l.t("保存常用口令或长篇 Markdown 任务指令，新建定时任务时一键套用", "Save quick resume prompts or long Markdown playbooks for 1-click reuse")
            ) {
                TextField(l.t("搜索模板…", "Search templates…"), text: $templateSearchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 190)

                Button { showingNewTemplateSheet = true } label: {
                    Label(l.t("新建模板", "New Template"), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .fixedSize()
            }

            Divider().opacity(0.6)

            if filteredTemplates.isEmpty {
                EmptyStateCard(
                    icon: "doc.text.magnifyingglass",
                    title: l.t("暂无匹配的模板", "No matching templates"),
                    subtitle: l.t("可以把「继续」「先跑全量测试再修复」或长篇开发规范存成模板，随时一键复用。", "Save frequent instructions or long Markdown prompts for instant reuse.")
                ) {
                    Button { showingNewTemplateSheet = true } label: {
                        Label(l.t("新建模板", "New Template"), systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 320), spacing: 14)],
                        spacing: 14
                    ) {
                        ForEach(Array(filteredTemplates.enumerated()), id: \.element.id) { idx, tpl in
                            ElevatedCard(cornerRadius: DS.Radius.card, padding: 15) {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack(alignment: .top) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(tpl.name)
                                                .font(.headline)
                                                .lineLimit(1)
                                            Text(l.t("\(tpl.content.count) 字符 · ~\(max(1, tpl.content.utf8.count / 3)) tok", "\(tpl.content.count) chars · ~\(max(1, tpl.content.utf8.count / 3)) tok"))
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.tertiary)
                                        }
                                        Spacer()
                                        HoverIconButton(
                                            systemImage: "doc.on.doc",
                                            tint: .secondary,
                                            helpText: l.t("复制正文", "Copy Content"),
                                            size: 24
                                        ) {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(tpl.content, forType: .string)
                                            viewModel.showBanner(l.t("已复制模板内容", "Copied template"))
                                        }
                                        HoverIconButton(
                                            systemImage: "pencil",
                                            tint: .secondary,
                                            helpText: l.t("编辑模板", "Edit"),
                                            size: 24
                                        ) {
                                            editingTemplate = tpl
                                        }
                                        HoverIconButton(
                                            systemImage: "trash",
                                            tint: .red,
                                            helpText: l.t("删除模板", "Delete"),
                                            size: 24
                                        ) {
                                            pendingDeleteTemplate = tpl
                                        }
                                    }

                                    Text(tpl.content)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(5)
                                        .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
                                        .padding(9)
                                        .background(
                                            RoundedRectangle(cornerRadius: DS.Radius.inner, style: .continuous)
                                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.03))
                                        )

                                    HStack {
                                        Spacer()
                                        Button {
                                            viewModel.openNewTaskWithTemplate(tpl)
                                        } label: {
                                            Label(l.t("用此模板新建任务", "Use in New Task"), systemImage: "bell.badge.fill")
                                        }
                                        .controlSize(.small)
                                        .buttonStyle(.bordered)
                                    }
                                }
                            }
                            .staggeredAppear(index: idx)
                        }
                    }
                    .padding(22)
                }
            }
        }
    }

    // MARK: - Shared Helpers

    private func pageHeader<Actions: View>(
        title: String,
        subtitle: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title2.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 10)
            HStack(spacing: 8) { actions() }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    private func sectionTitle(_ text: String, count: Int, accent: Color) -> some View {
        HStack(spacing: 6) {
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(accent.opacity(0.14), in: Capsule())
                .foregroundStyle(accent)
        }
    }

    private static func fullDate(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"; return f.string(from: date)
    }

    private static func hhmm(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: date)
    }

    private static func hhmmss(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: date)
    }
}

private struct TemplateEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let l: L10n
    @State private var name: String
    @State private var content: String
    private let templateId: UUID
    let onSave: (PromptTemplate) -> Void

    init(l: L10n, template: PromptTemplate, onSave: @escaping (PromptTemplate) -> Void) {
        self.l = l
        self.templateId = template.id
        _name = State(initialValue: template.name)
        _content = State(initialValue: template.content)
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(name.isEmpty ? l.t("新建提示词模板", "New Prompt Template") : l.t("编辑提示词模板", "Edit Template"))
                .font(.title3.weight(.semibold))

            TextField(l.t("模板名称", "Template name"), text: $name)
                .textFieldStyle(.roundedBorder)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(l.t("提示词内容（支持多行 Markdown）", "Prompt content (multiline Markdown supported)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(content.count) chars")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                TextEditor(text: $content)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 280)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                Spacer()
                Button(l.t("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(l.t("保存模板", "Save")) {
                    onSave(PromptTemplate(
                        id: templateId,
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                        content: content
                    ))
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("s", modifiers: .command)
                .disabled(
                    name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(20)
        .frame(width: 660, height: 480)
    }
}
