import SwiftUI
import AppKit
import CodexSchedulerCore

public struct MainDashboardView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var threadSearchText = ""
    @State private var onlyLoadedThreads = false
    @State private var selectedThreadIdsForBatch: Set<String> = []
    @State private var selectedHistoryId: UUID?
    @State private var selectedLogContent: String = ""
    @State private var editingTemplate: PromptTemplate?
    @State private var showingNewTemplateSheet = false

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
                template: tpl,
                onSave: { updated in
                    viewModel.saveTemplate(updated)
                }
            )
        }
        .sheet(isPresented: $showingNewTemplateSheet) {
            TemplateEditorSheet(
                template: PromptTemplate(name: "", content: ""),
                onSave: { created in
                    viewModel.saveTemplate(created)
                }
            )
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(DashboardSection.allCases, selection: $viewModel.selectedSection) { section in
                HStack {
                    Label(section.rawValue, systemImage: section.icon)
                    Spacer()
                    if section == .tasks && !viewModel.activeTasks.isEmpty {
                        Text("\(viewModel.activeTasks.count)")
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.18))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(Capsule())
                    } else if section == .threads {
                        Text("\(viewModel.loadedThreads.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .tag(section)
            }
            .listStyle(.sidebar)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(viewModel.isDesktopRunning ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(viewModel.isDesktopRunning ? "ChatGPT 桌面端运行中" : "ChatGPT 桌面端未运行")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let ver = viewModel.codexVersion {
                    Text(ver)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }

                Toggle(isOn: Binding(
                    get: { viewModel.preventIdleSleep },
                    set: { viewModel.setPreventIdleSleep($0) }
                )) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("待执行时防休眠")
                            .font(.caption)
                        Text(viewModel.sleepAssertionActive ? "IOPMAssertion 生效中" : "无近期任务时自动释放")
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
                    Text("登录时常驻菜单栏")
                        .font(.caption)
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                Text("提示：请勿合盖睡眠；关闭本窗口后仍驻留顶部菜单栏，定时任务由 launchd 独立触发。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 225, max: 260)
    }

    private func bannerBar(message: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .red : .green)
            Text(message)
                .font(.caption)
            Spacer()
            Button {
                viewModel.bannerMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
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
        case .tasks:
            tasksView
        case .history:
            historyView
        case .threads:
            threadsView
        case .templates:
            templatesView
        }
    }

    // MARK: - Tasks Page

    private var tasksView: some View {
        VStack(spacing: 0) {
            pageHeader(
                title: "定时任务",
                subtitle: "由 macOS launchd 原生触发，关闭应用与锁屏均不影响执行"
            ) {
                Button {
                    viewModel.refreshAll()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                Button {
                    viewModel.openNewTaskEditor()
                } label: {
                    Label("新建任务", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let limit = viewModel.usageLimit, limit.isFuture {
                        dashboardUsageLimitBanner(limit)
                    }

                    if viewModel.tasks.isEmpty {
                        emptyTasksPlaceholder
                    } else {
                        if !viewModel.activeTasks.isEmpty {
                            sectionTitle("等待触发 (\(viewModel.activeTasks.count))")
                            ForEach(viewModel.activeTasks) { task in
                                taskCard(task)
                            }
                        }

                        if !viewModel.inactiveTasks.isEmpty {
                            sectionTitle("已暂停或已完成 (\(viewModel.inactiveTasks.count))")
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
        let resetStr = Self.timeHHMM(limit.resetAt)
        let recStr = Self.timeHHMM(limit.recommendedResumeDate)
        return HStack(spacing: 14) {
            Image(systemName: "hourglass.circle.fill")
                .font(.title)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("检测到 Codex 限额将于 \(resetStr) 重置（\(viewModel.countdownText(to: limit.resetAt))）")
                    .font(.headline)
                Text("可一键为当前已加载的 \(viewModel.loadedThreads.count) 个桌面端窗口创建 \(recStr) 定时任务，支持自由增减窗口或改写长提示词。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("\(recStr) 一键定时「继续」") {
                viewModel.openQuickLimitResumeEditor()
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
            Image(systemName: "clock.badge.checkmark")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("还没有配置定时任务")
                .font(.title3.weight(.medium))
            Text("点击右上角「新建任务」，选择任意 Codex 窗口并填写「继续」或自定义长提示词，设置触发时间即可。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            Button {
                viewModel.openNewTaskEditor()
            } label: {
                Label("创建第一个定时任务", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }

    private func taskCard(_ task: ScheduledTask) -> some View {
        let loadedSet = Set(viewModel.loadedThreads.map(\.id))
        let nextDate = task.nextFireDate(after: viewModel.now)
        let isRunning = viewModel.runningTaskIds.contains(task.id)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(task.title)
                            .font(.headline)
                        tagBadge(task.schedule.displayText, color: task.enabled && nextDate != nil ? .blue : .secondary)
                        tagBadge(task.dispatchOrder.displayText, color: .secondary)
                        tagBadge(task.deliveryMode.shortName, color: .secondary)
                    }
                    HStack(spacing: 12) {
                        if let nextDate {
                            Label("下次触发：\(Self.fullDateString(nextDate))（\(viewModel.countdownText(to: nextDate))）", systemImage: "clock")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.blue)
                        } else {
                            Label(task.enabled ? "单次时间已过" : "已暂停 / 已完成", systemImage: "pause.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let last = task.lastRunAt {
                            Text("上次运行：\(Self.fullDateString(last))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                Spacer()

                HStack(spacing: 6) {
                    if isRunning {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button {
                            viewModel.runTaskNow(task)
                        } label: {
                            Label("立即执行", systemImage: "play.fill")
                        }
                        .controlSize(.small)
                    }

                    Button {
                        viewModel.openEditTaskEditor(task)
                    } label: {
                        Text("编辑")
                    }
                    .controlSize(.small)

                    Button {
                        viewModel.toggleTask(task)
                    } label: {
                        Text(task.enabled ? "暂停" : "启用")
                    }
                    .controlSize(.small)

                    Menu {
                        Button("复制为新任务") {
                            viewModel.duplicateTask(task)
                        }
                        Divider()
                        Button("删除任务", role: .destructive) {
                            viewModel.deleteTask(task)
                        }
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
                    HStack(alignment: .top, spacing: 8) {
                        let loaded = loadedSet.contains(target.threadId)
                        Circle()
                            .fill(loaded ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                            .padding(.top, 5)
                            .help(loaded ? "已在 ChatGPT 桌面端加载" : "未在桌面端加载")
                        Text(target.threadName)
                            .font(.subheadline.weight(.medium))
                            .frame(minWidth: 130, alignment: .leading)
                            .lineLimit(1)
                        Text(target.promptPreview)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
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
                title: "执行历史",
                subtitle: "记录每次触发的发送方式、返回码与桌面端消费校验结果"
            ) {
                Button {
                    NSWorkspace.shared.open(viewModel.paths.logsDirectory)
                } label: {
                    Label("打开日志目录", systemImage: "folder")
                }
                Button {
                    viewModel.refreshAll()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
            }

            Divider()

            if viewModel.history.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text("暂无执行记录")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(viewModel.history, selection: $selectedHistoryId) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: record.overallSuccess ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(record.overallSuccess ? .green : .red)
                                Text(record.taskTitle)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Spacer()
                            }
                            HStack {
                                Text(Self.fullDateString(record.startedAt))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                let ok = record.targetResults.filter { $0.exitCode == 0 }.count
                                Text("\(ok)/\(record.targetResults.count) 成功")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        .tag(record.id)
                    }
                    .frame(minWidth: 250, idealWidth: 280, maxWidth: 340)
                    .onChange(of: selectedHistoryId) { _, newId in
                        loadLogForRecord(id: newId)
                    }
                    .onAppear {
                        if selectedHistoryId == nil, let first = viewModel.history.first {
                            selectedHistoryId = first.id
                            loadLogForRecord(id: first.id)
                        }
                    }

                    if let record = viewModel.history.first(where: { $0.id == selectedHistoryId }) ?? viewModel.history.first {
                        historyDetailPane(record)
                    } else {
                        Text("选择一条历史记录查看详情")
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
                        Text(record.taskTitle)
                            .font(.title3.weight(.semibold))
                        Text("执行时间：\(Self.fullDateString(record.startedAt)) → \(Self.timeHHMMSS(record.finishedAt))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.logPath)])
                    } label: {
                        Label("在 Finder 中显示", systemImage: "doc.text.magnifyingglass")
                    }
                    .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: 8) {
                    ForEach(record.targetResults) { res in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: res.exitCode == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(res.exitCode == 0 ? .green : .red)
                                Text(res.threadName)
                                    .font(.subheadline.weight(.medium))
                                tagBadge(res.method, color: .blue)
                                tagBadge("RC=\(res.exitCode)", color: res.exitCode == 0 ? .green : .red)
                                if res.consumedConfirmed {
                                    tagBadge("已确认消费", color: .green)
                                }
                                Spacer()
                                Button("看输出") {
                                    selectedLogContent = (try? String(contentsOfFile: res.logPath, encoding: .utf8)) ?? "无法读取日志：\(res.logPath)"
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
                    Text("日志原文")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("主日志") {
                        selectedLogContent = (try? String(contentsOfFile: record.logPath, encoding: .utf8)) ?? ""
                    }
                    .controlSize(.mini)
                }

                Text(selectedLogContent.isEmpty ? "(空日志)" : selectedLogContent)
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

    // MARK: - Threads Page

    private var filteredThreads: [CodexThread] {
        viewModel.threads.filter { t in
            if onlyLoadedThreads && !t.isLoadedInDesktop { return false }
            let q = threadSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return t.name.lowercased().contains(q)
                || t.cwd.lowercased().contains(q)
                || t.id.lowercased().contains(q)
        }
    }

    private var threadsView: some View {
        VStack(spacing: 0) {
            pageHeader(
                title: "Codex 窗口列表",
                subtitle: "只读读取 ~/.codex/state_5.sqlite 与活跃锁状态，绿色表示已在桌面端加载"
            ) {
                if !selectedThreadIdsForBatch.isEmpty {
                    Button {
                        let chosen = viewModel.threads.filter { selectedThreadIdsForBatch.contains($0.id) }
                        viewModel.openNewTaskEditor(preselectedThreads: chosen)
                        selectedThreadIdsForBatch.removeAll()
                    } label: {
                        Label("为已选 \(selectedThreadIdsForBatch.count) 个窗口新建定时", systemImage: "calendar.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button {
                    viewModel.refreshAll()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
            }

            Divider()

            HStack(spacing: 12) {
                TextField("搜索窗口名称、目录或 UUID…", text: $threadSearchText)
                    .textFieldStyle(.roundedBorder)
                Toggle("仅看桌面端已加载 (\(viewModel.loadedThreads.count))", isOn: $onlyLoadedThreads)
                    .toggleStyle(.checkbox)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            List(filteredThreads) { thread in
                HStack(spacing: 10) {
                    Toggle("", isOn: Binding(
                        get: { selectedThreadIdsForBatch.contains(thread.id) },
                        set: { checked in
                            if checked {
                                selectedThreadIdsForBatch.insert(thread.id)
                            } else {
                                selectedThreadIdsForBatch.remove(thread.id)
                            }
                        }
                    ))
                    .labelsHidden()

                    Circle()
                        .fill(thread.isLoadedInDesktop ? Color.green : Color.orange.opacity(0.7))
                        .frame(width: 9, height: 9)
                        .help(thread.isLoadedInDesktop ? "已在桌面端加载，codex queue 可直接触发" : "未在桌面端加载，建议先在桌面端点开")

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            if thread.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text(thread.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            tagBadge(thread.isLoadedInDesktop ? "桌面端已加载" : "未加载", color: thread.isLoadedInDesktop ? .green : .orange)
                        }
                        HStack(spacing: 10) {
                            Text(thread.shortCwd)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if !thread.model.isEmpty {
                                Text("\(thread.model) (\(thread.reasoningEffort))")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Text(Self.fullDateString(thread.updatedAt))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Spacer()

                    Button("定时发送") {
                        viewModel.openNewTaskEditor(preselectedThreads: [thread])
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
                title: "常用提示词模板",
                subtitle: "支持保存短口令（如「继续」）或长篇多行任务规范，新建定时任务时一键套用"
            ) {
                Button {
                    showingNewTemplateSheet = true
                } label: {
                    Label("新建模板", systemImage: "plus")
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
                                Text("\(tpl.content.count) 字符")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                Button("编辑") {
                                    editingTemplate = tpl
                                }
                                .controlSize(.small)
                                Button(role: .destructive) {
                                    viewModel.deleteTemplate(tpl)
                                } label: {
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

    // MARK: - Helpers

    private func pageHeader<Actions: View>(
        title: String,
        subtitle: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title2.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
                actions()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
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

    private static func fullDateString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: date)
    }

    private static func timeHHMM(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    private static func timeHHMMSS(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }
}

private struct TemplateEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var content: String
    private let templateId: UUID
    let onSave: (PromptTemplate) -> Void

    init(template: PromptTemplate, onSave: @escaping (PromptTemplate) -> Void) {
        self.templateId = template.id
        _name = State(initialValue: template.name)
        _content = State(initialValue: template.content)
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(name.isEmpty ? "新建提示词模板" : "编辑提示词模板")
                .font(.title3.weight(.semibold))

            TextField("模板名称（例如：V1.4 主控任务）", text: $name)
                .textFieldStyle(.roundedBorder)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("提示词内容（支持多行 Markdown）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(content.count) 字符")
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
                Button("取消") { dismiss() }
                Button("保存模板") {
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
        .frame(width: 620, height: 460)
    }
}
