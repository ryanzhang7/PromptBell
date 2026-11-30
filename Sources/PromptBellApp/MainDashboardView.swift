import SwiftUI
import AppKit
import PromptBellCore

public struct MainDashboardView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var sessionSearchText = ""
    @State private var selectedProviderFilter: ProviderID? = nil
    @State private var onlyLoadedCodex = false
    @State private var selectedSessionIdsForBatch: Set<String> = []
    @State private var selectedHistoryId: UUID?
    @State private var selectedLogContent: String = ""
    @State private var editingTemplate: PromptTemplate?
    @State private var showingNewTemplateSheet = false

    private var l: L10n { viewModel.l10n }

    public var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            VStack(spacing: 0) {
                if let banner = viewModel.bannerMessage {
                    bannerBar(message: banner, isError: viewModel.bannerIsError)
                }
                detailContent
            }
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
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(DashboardSection.allCases, selection: $viewModel.selectedSection) { section in
                HStack {
                    Label(section.title(l), systemImage: section.icon)
                    Spacer()
                    if section == .tasks && !viewModel.activeTasks.isEmpty {
                        Text("\(viewModel.activeTasks.count)")
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.18))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(Capsule())
                    } else if section == .sessions {
                        Text("\(viewModel.sessions.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .tag(section)
            }
            .listStyle(.sidebar)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text(l.t("已检测 AI 引擎", "Detected Providers"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                ForEach(viewModel.providerStatuses.filter { $0.provider != .customCommand }) { st in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(st.installed ? st.provider.brandColor : Color.secondary.opacity(0.35))
                            .frame(width: 7, height: 7)
                        Text(st.provider.displayName)
                            .font(.caption)
                        Spacer()
                        if st.provider == .codex && st.desktopRunning {
                            Text(l.t("桌面运行中", "Desktop"))
                                .font(.caption2)
                                .foregroundStyle(.green)
                        } else if st.installed {
                            Text(l.t("可用", "Ready"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(l.t("未安装", "Missing"))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                Divider()

                Toggle(isOn: Binding(
                    get: { viewModel.preventIdleSleep },
                    set: { viewModel.setPreventIdleSleep($0) }
                )) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(l.t("待执行时防休眠", "Prevent Idle Sleep"))
                            .font(.caption)
                        Text(viewModel.sleepAssertionActive
                            ? l.t("IOPMAssertion 生效中", "Assertion active")
                            : l.t("无近期任务时自动释放", "Idle when empty"))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                Toggle(isOn: Binding(
                    get: { viewModel.loginItemEnabled },
                    set: { viewModel.setLoginItemEnabled($0) }
                )) {
                    Text(l.t("登录时常驻菜单栏", "Launch at Login"))
                        .font(.caption)
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                HStack {
                    Text(l.t("界面语言", "Language"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { viewModel.language },
                        set: { viewModel.setLanguage($0) }
                    )) {
                        Text(l.t("自动", "Auto")).tag(AppLanguage.system)
                        Text("中文").tag(AppLanguage.zhHans)
                        Text("EN").tag(AppLanguage.english)
                    }
                    .labelsHidden()
                    .controlSize(.mini)
                    .frame(width: 78)
                }

                Text(l.t(
                    "提示：请勿合盖睡眠；关闭主窗口后自动驻留顶部菜单栏。",
                    "Tip: Keep lid open; closing this window keeps PromptBell in the menu bar."
                ))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
        }
        .navigationSplitViewColumnWidth(min: 215, ideal: 240, max: 270)
    }

    private func bannerBar(message: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .red : .green)
            Text(message)
                .font(.caption)
            Spacer()
            Button { viewModel.bannerMessage = nil } label: {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(isError ? Color.red.opacity(0.1) : Color.green.opacity(0.1))
    }

    @ViewBuilder
    private var detailContent: some View {
        switch viewModel.selectedSection {
        case .tasks: tasksView
        case .history: historyView
        case .sessions: sessionsView
        case .templates: templatesView
        }
    }

    // MARK: - Tasks Page

    private var tasksView: some View {
        VStack(spacing: 0) {
            pageHeader(
                title: l.t("定时任务", "Scheduled Tasks"),
                subtitle: l.t(
                    "支持 Codex / Claude Code / Gemini CLI / 自定义命令；原生 launchd 触发，免辅助功能、锁屏照常执行",
                    "Supports Codex, Claude Code, Gemini CLI & Custom CLI via native macOS launchd — works while locked"
                )
            ) {
                Button { viewModel.refreshAll() } label: {
                    Label(l.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                }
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
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(viewModel.activeUsageLimits, id: \.provider) { limit in
                        dashboardUsageLimitBanner(limit)
                    }

                    if viewModel.tasks.isEmpty {
                        emptyTasksPlaceholder
                    } else {
                        if !viewModel.activeTasks.isEmpty {
                            sectionTitle(l.t("等待触发 (\(viewModel.activeTasks.count))", "Upcoming (\(viewModel.activeTasks.count))"))
                            ForEach(viewModel.activeTasks) { task in
                                taskCard(task)
                            }
                        }

                        if !viewModel.inactiveTasks.isEmpty {
                            sectionTitle(l.t("已暂停或已完成 (\(viewModel.inactiveTasks.count))", "Paused or Completed (\(viewModel.inactiveTasks.count))"))
                            ForEach(viewModel.inactiveTasks) { task in
                                taskCard(task)
                            }
                        }
                    }
                }
                .padding(20)
            }
        }
    }

    private func dashboardUsageLimitBanner(_ limit: UsageLimitInfo) -> some View {
        let resetStr = Self.hhmm(limit.resetAt)
        let recStr = Self.hhmm(limit.recommendedResumeDate)
        return HStack(spacing: 14) {
            Image(systemName: "hourglass.circle.fill")
                .font(.title)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(l.t(
                    "检测到 \(limit.provider.displayName) 限额将于 \(resetStr) 重置（\(l.countdown(limit.resetAt, now: viewModel.now))）",
                    "\(limit.provider.displayName) usage limit resets at \(resetStr) (\(l.countdown(limit.resetAt, now: viewModel.now)))"
                ))
                .font(.headline)
                Text(l.t(
                    "可一键创建 \(recStr) 定时任务（自动预选活跃窗口并启用限额未解封自动退避重试）。",
                    "Schedule a \(recStr) resume task with auto-backoff retry if the window lifts slightly late."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button(l.t("\(recStr) 一键定时「继续」", "Schedule at \(recStr)")) {
                viewModel.openQuickLimitResumeEditor(for: limit)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        .padding(14)
        .background(Color.orange.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.orange.opacity(0.25), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var emptyTasksPlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "bell.badge")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(l.t("还没有配置定时任务", "No scheduled tasks yet"))
                .font(.title3.weight(.medium))
            Text(l.t(
                "支持定时向 Codex / Claude Code / Gemini CLI 已有会话发送「继续」或长提示词，也支持新建定时开发与巡检任务。",
                "Schedule resume prompts or brand-new tasks across Codex, Claude Code, Gemini CLI, or custom CLIs."
            ))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 460)
            Button {
                viewModel.openNewTaskEditor()
            } label: {
                Label(l.t("创建第一个定时任务", "Create First Task"), systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }

    private func taskCard(_ task: ScheduledTask) -> some View {
        let loadedSet = Set(viewModel.loadedCodexSessions.map(\.sessionId))
        let nextDate = task.nextFireDate(after: viewModel.now)
        let isRunning = viewModel.runningTaskIds.contains(task.id)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        ForEach(task.involvedProviders) { p in
                            tagBadge(p.displayName, color: p.brandColor)
                        }
                        Text(task.title)
                            .font(.headline)
                        tagBadge(l.scheduleDisplay(task.schedule), color: task.enabled && nextDate != nil ? .blue : .secondary)
                        tagBadge(l.dispatchOrderDisplay(task.dispatchOrder), color: .secondary)
                        if task.retryPolicy.enabled {
                            tagBadge(l.t("自动退避重试", "Auto-Retry"), color: .orange)
                        }
                    }
                    HStack(spacing: 12) {
                        if let nextDate {
                            Label(
                                l.t(
                                    "下次触发：\(Self.fullDate(nextDate))（\(l.countdown(nextDate, now: viewModel.now))）",
                                    "Next: \(Self.fullDate(nextDate)) (\(l.countdown(nextDate, now: viewModel.now)))"
                                ),
                                systemImage: "clock"
                            )
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.blue)
                        } else {
                            Label(
                                task.enabled ? l.t("单次时间已过", "Expired") : l.t("已暂停 / 已完成", "Paused / Done"),
                                systemImage: "pause.circle"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        if let last = task.lastRunAt {
                            Text(l.t("上次运行：\(Self.fullDate(last))", "Last run: \(Self.fullDate(last))"))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                Spacer()

                HStack(spacing: 6) {
                    if isRunning {
                        ProgressView().controlSize(.small)
                    } else {
                        Button { viewModel.runTaskNow(task) } label: {
                            Label(l.t("立即执行", "Run"), systemImage: "play.fill")
                        }
                        .controlSize(.small)
                    }
                    Button(l.t("编辑", "Edit")) { viewModel.openEditTaskEditor(task) }
                        .controlSize(.small)
                    Button(task.enabled ? l.t("暂停", "Pause") : l.t("启用", "Enable")) { viewModel.toggleTask(task) }
                        .controlSize(.small)

                    Menu {
                        Button(l.t("复制为新任务", "Duplicate")) { viewModel.duplicateTask(task) }
                        Divider()
                        Button(l.t("删除任务", "Delete"), role: .destructive) { viewModel.deleteTask(task) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 24)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                ForEach(task.targets) { target in
                    HStack(alignment: .center, spacing: 8) {
                        Circle()
                            .fill(target.provider == .codex && target.kind == .existingSession
                                ? (loadedSet.contains(target.threadId) ? Color.green : Color.orange)
                                : target.provider.brandColor)
                            .frame(width: 7, height: 7)
                        Text(target.provider.displayName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(target.provider.brandColor)
                            .frame(width: 72, alignment: .leading)
                        Text(target.threadName)
                            .font(.subheadline.weight(.medium))
                            .frame(minWidth: 120, alignment: .leading)
                            .lineLimit(1)
                        Text(target.promptPreview)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        if target.provider == .codex && target.kind == .existingSession && !loadedSet.contains(target.threadId) {
                            Button(l.t("激活桌面窗口", "Open in Desktop")) {
                                _ = viewModel.registry.codex.openSessionInDesktop(sessionId: target.threadId)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { viewModel.refreshAll() }
                            }
                            .controlSize(.mini)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - History Page

    private var historyView: some View {
        VStack(spacing: 0) {
            pageHeader(
                title: l.t("执行历史", "Run History"),
                subtitle: l.t("查看每次触发的 Provider、返回码、限额重试与原始输出日志", "Inspect delivery method, exit codes, backoff retries, and raw logs")
            ) {
                Button { NSWorkspace.shared.open(viewModel.paths.logsDirectory) } label: {
                    Label(l.t("日志目录", "Logs Folder"), systemImage: "folder")
                }
                Button { viewModel.refreshAll() } label: {
                    Label(l.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                }
            }

            Divider()

            if viewModel.history.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text(l.t("暂无执行记录", "No run history yet"))
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(viewModel.history, selection: $selectedHistoryId) { record in
                        VStack(alignment: .leading, spacing: 4) {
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
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.orange)
                                }
                                Spacer()
                                let ok = record.targetResults.filter { $0.exitCode == 0 && !$0.hitUsageLimitAgain }.count
                                Text("\(ok)/\(record.targetResults.count)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        .tag(record.id)
                    }
                    .frame(minWidth: 250, idealWidth: 280, maxWidth: 340)
                    .onChange(of: selectedHistoryId) { _, newId in loadLogForRecord(id: newId) }
                    .onAppear {
                        if selectedHistoryId == nil, let first = viewModel.history.first {
                            selectedHistoryId = first.id
                            loadLogForRecord(id: first.id)
                        }
                    }

                    if let record = viewModel.history.first(where: { $0.id == selectedHistoryId }) ?? viewModel.history.first {
                        historyDetailPane(record)
                    } else {
                        Text(l.t("选择一条记录查看详情", "Select a run to inspect"))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
    }

    private func historyDetailPane(_ record: RunRecord) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(record.taskTitle)
                                .font(.title3.weight(.semibold))
                            if record.retryAttempt > 0 {
                                tagBadge(l.t("第 \(record.retryAttempt) 次重试", "Retry #\(record.retryAttempt)"), color: .orange)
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
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.logPath)])
                    } label: {
                        Label(l.t("在 Finder 显示", "Reveal in Finder"), systemImage: "doc.text.magnifyingglass")
                    }
                    .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: 8) {
                    ForEach(record.targetResults) { res in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Image(systemName: (res.exitCode == 0 && !res.hitUsageLimitAgain) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle((res.exitCode == 0 && !res.hitUsageLimitAgain) ? .green : (res.hitUsageLimitAgain ? .orange : .red))
                                tagBadge(res.provider.displayName, color: res.provider.brandColor)
                                Text(res.threadName)
                                    .font(.subheadline.weight(.medium))
                                tagBadge(res.method, color: .secondary)
                                tagBadge("RC=\(res.exitCode)", color: res.exitCode == 0 ? .green : .red)
                                if res.hitUsageLimitAgain {
                                    tagBadge(l.t("仍命中限额", "Still Limited"), color: .orange)
                                } else if res.consumedConfirmed {
                                    tagBadge(l.t("已确认", "Confirmed"), color: .green)
                                }
                                Spacer()
                                Button(l.t("看输出", "Output")) {
                                    selectedLogContent = (try? String(contentsOfFile: res.logPath, encoding: .utf8)) ?? ""
                                }
                                .controlSize(.mini)
                            }
                            Text(res.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }

                HStack {
                    Text(l.t("日志原文", "Log Output"))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button(l.t("查看主日志", "Main Log")) {
                        selectedLogContent = (try? String(contentsOfFile: record.logPath, encoding: .utf8)) ?? ""
                    }
                    .controlSize(.mini)
                }

                Text(selectedLogContent.isEmpty ? "(empty)" : selectedLogContent)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .padding(18)
        }
    }

    private func loadLogForRecord(id: UUID?) {
        guard let id, let rec = viewModel.history.first(where: { $0.id == id }) else {
            selectedLogContent = ""
            return
        }
        selectedLogContent = (try? String(contentsOfFile: rec.logPath, encoding: .utf8)) ?? ""
    }

    // MARK: - Sessions Page

    private var filteredSessions: [AgentSession] {
        viewModel.sessions.filter { s in
            if let f = selectedProviderFilter, s.provider != f { return false }
            if onlyLoadedCodex && !s.isLoadedInDesktop { return false }
            let q = sessionSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return s.name.lowercased().contains(q)
                || s.cwd.lowercased().contains(q)
                || s.sessionId.lowercased().contains(q)
        }
    }

    private var sessionsView: some View {
        VStack(spacing: 0) {
            pageHeader(
                title: l.t("AI 会话列表", "AI Sessions"),
                subtitle: l.t("统一聚合本地 Codex / Claude Code / Gemini CLI 会话（全部只读）", "Read-only unified discovery across Codex, Claude Code, and Gemini CLI")
            ) {
                if !selectedSessionIdsForBatch.isEmpty {
                    Button {
                        let chosen = viewModel.sessions.filter { selectedSessionIdsForBatch.contains($0.id) }
                        viewModel.openNewTaskEditor(preselectedSessions: chosen)
                        selectedSessionIdsForBatch.removeAll()
                    } label: {
                        Label(
                            l.t("为已选 \(selectedSessionIdsForBatch.count) 个会话新建定时", "Schedule \(selectedSessionIdsForBatch.count) Selected"),
                            systemImage: "bell.badge.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button { viewModel.refreshAll() } label: {
                    Label(l.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                }
            }

            Divider()

            HStack(spacing: 10) {
                Picker("", selection: $selectedProviderFilter) {
                    Text(l.t("全部", "All")).tag(ProviderID?.none)
                    Text("Codex").tag(ProviderID?.some(.codex))
                    Text("Claude Code").tag(ProviderID?.some(.claudeCode))
                    Text("Gemini CLI").tag(ProviderID?.some(.geminiCLI))
                }
                .pickerStyle(.segmented)
                .frame(width: 310)

                TextField(l.t("搜索名称、目录或会话 ID…", "Search title, path, or session ID…"), text: $sessionSearchText)
                    .textFieldStyle(.roundedBorder)

                Toggle(l.t("仅已加载", "Loaded only"), isOn: $onlyLoadedCodex)
                    .toggleStyle(.checkbox)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            List(filteredSessions) { session in
                HStack(spacing: 10) {
                    Toggle("", isOn: Binding(
                        get: { selectedSessionIdsForBatch.contains(session.id) },
                        set: { checked in
                            if checked { selectedSessionIdsForBatch.insert(session.id) }
                            else { selectedSessionIdsForBatch.remove(session.id) }
                        }
                    ))
                    .labelsHidden()

                    tagBadge(session.provider.displayName, color: session.provider.brandColor)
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
                            if session.provider == .codex {
                                tagBadge(
                                    session.isLoadedInDesktop ? l.t("桌面已加载", "Loaded") : l.t("未加载", "Unloaded"),
                                    color: session.isLoadedInDesktop ? .green : .orange
                                )
                            }
                            if let tok = session.formattedTokens {
                                tagBadge(tok, color: (session.estimatedTokens ?? 0) > 120_000 ? .orange : .secondary)
                            }
                        }
                        HStack(spacing: 10) {
                            Text(session.shortCwd)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if !session.model.isEmpty {
                                Text(session.model)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Text(Self.fullDate(session.updatedAt))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Spacer()

                    if session.provider == .codex && !session.isLoadedInDesktop {
                        Button(l.t("在桌面端激活", "Open")) {
                            viewModel.activateSessionInDesktop(session)
                        }
                        .controlSize(.small)
                    }

                    Button(l.t("定时发送", "Schedule")) {
                        viewModel.openNewTaskEditor(preselectedSessions: [session])
                    }
                    .controlSize(.small)
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Templates Page

    private var templatesView: some View {
        VStack(spacing: 0) {
            pageHeader(
                title: l.t("常用提示词模板", "Prompt Templates"),
                subtitle: l.t("保存常用口令或几千字多行任务规范，新建定时任务时一键套用", "Save quick resume prompts or long Markdown playbooks for 1-click reuse")
            ) {
                Button { showingNewTemplateSheet = true } label: {
                    Label(l.t("新建模板", "New Template"), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(viewModel.templates) { tpl in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(tpl.name)
                                    .font(.headline)
                                Spacer()
                                Text(l.t("\(tpl.content.count) 字符", "\(tpl.content.count) chars"))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                Button(l.t("编辑", "Edit")) { editingTemplate = tpl }
                                    .controlSize(.small)
                                Button(role: .destructive) { viewModel.deleteTemplate(tpl) } label: {
                                    Image(systemName: "trash")
                                }
                                .controlSize(.small)
                            }
                            Text(tpl.content)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(14)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(20)
            }
        }
    }

    // MARK: - Shared Helpers

    private func pageHeader<Actions: View>(
        title: String,
        subtitle: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) { actions() }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
    }

    private func tagBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(RoundedRectangle(cornerRadius: 5))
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
                Button(l.t("保存模板", "Save")) {
                    onSave(PromptTemplate(
                        id: templateId,
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                        content: content
                    ))
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(20)
        .frame(width: 640, height: 470)
    }
}
