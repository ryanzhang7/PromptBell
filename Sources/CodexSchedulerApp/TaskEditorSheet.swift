import SwiftUI
import CodexSchedulerCore

private struct EditableTarget: Identifiable {
    let id: UUID
    let threadId: String
    let threadName: String
    let cwd: String
    let reasoningEffort: String
    var promptText: String

    init(
        id: UUID = UUID(),
        threadId: String,
        threadName: String,
        cwd: String,
        reasoningEffort: String = "max",
        promptText: String = "继续"
    ) {
        self.id = id
        self.threadId = threadId
        self.threadName = threadName
        self.cwd = cwd
        self.reasoningEffort = reasoningEffort
        self.promptText = promptText
    }
}

private enum ScheduleModeTab: String, CaseIterable, Identifiable {
    case once = "单次定时"
    case daily = "每日重复"
    case weekly = "每周重复"
    var id: String { rawValue }
}

private enum DispatchModeTab: String, CaseIterable, Identifiable {
    case parallel = "并行发送"
    case serial = "串行发送"
    var id: String { rawValue }
}

public struct TaskEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: AppViewModel
    let context: EditorDraftContext

    @State private var title: String = ""
    @State private var scheduleTab: ScheduleModeTab = .once
    @State private var fireDate: Date = Date().addingTimeInterval(3600)
    @State private var repeatHour: Int = 9
    @State private var repeatMinute: Int = 0
    @State private var repeatWeekday: Int = 2 // 周一
    @State private var dispatchTab: DispatchModeTab = .parallel
    @State private var serialDelaySeconds: Int = 5
    @State private var deliveryMode: DeliveryMode = .queuePreferredWithFallback
    @State private var reopenChatGPTAfterFallback: Bool = true
    @State private var targets: [EditableTarget] = []
    @State private var showingThreadPicker: Bool = false
    @State private var pickerSearchText: String = ""
    @State private var validationError: String?

    private let weekdayOptions: [(Int, String)] = [
        (2, "周一"), (3, "周二"), (4, "周三"), (5, "周四"), (6, "周五"), (7, "周六"), (1, "周日")
    ]

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(context.editingTask == nil ? "新建定时任务" : "编辑定时任务")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("取消") { dismiss() }
                Button("保存并启用") {
                    saveAndDismiss()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let err = validationError {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    basicInfoSection
                    scheduleSection
                    strategySection
                    targetsSection
                }
                .padding(20)
            }
        }
        .frame(width: 780, height: 660)
        .onAppear(perform: populateInitialState)
    }

    private var basicInfoSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("任务名称")
                .font(.subheadline.weight(.semibold))
            TextField("例如：额度恢复后自动继续（留空将自动按窗口命名）", text: $title)
                .textFieldStyle(.roundedBorder)
        }
    }

    private var scheduleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("触发时间")
                .font(.subheadline.weight(.semibold))

            Picker("调度模式", selection: $scheduleTab) {
                ForEach(ScheduleModeTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            switch scheduleTab {
            case .once:
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        if let limit = viewModel.usageLimit, limit.isFuture {
                            let rec = limit.recommendedResumeDate
                            Button {
                                fireDate = rec
                            } label: {
                                Label("限额重置 +3 分 (\(Self.hhmm(rec)))", systemImage: "sparkles")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .controlSize(.small)
                        }

                        quickOffsetButton("+15 分钟", minutes: 15)
                        quickOffsetButton("+30 分钟", minutes: 30)
                        quickOffsetButton("+1 小时", minutes: 60)
                        quickOffsetButton("+2 小时", minutes: 120)
                        quickOffsetButton("+3 小时", minutes: 180)
                    }

                    DatePicker("精确时间：", selection: $fireDate, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                        .datePickerStyle(.field)
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            case .daily:
                HStack(spacing: 12) {
                    Text("每天")
                    Picker("小时", selection: $repeatHour) {
                        ForEach(0..<24, id: \.self) { h in
                            Text(String(format: "%02d 时", h)).tag(h)
                        }
                    }
                    .frame(width: 90)
                    Picker("分钟", selection: $repeatMinute) {
                        ForEach(0..<60, id: \.self) { m in
                            Text(String(format: "%02d 分", m)).tag(m)
                        }
                    }
                    .frame(width: 90)
                    Spacer()
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            case .weekly:
                HStack(spacing: 12) {
                    Text("每")
                    Picker("星期", selection: $repeatWeekday) {
                        ForEach(weekdayOptions, id: \.0) { item in
                            Text(item.1).tag(item.0)
                        }
                    }
                    .frame(width: 95)
                    Picker("小时", selection: $repeatHour) {
                        ForEach(0..<24, id: \.self) { h in
                            Text(String(format: "%02d 时", h)).tag(h)
                        }
                    }
                    .frame(width: 90)
                    Picker("分钟", selection: $repeatMinute) {
                        ForEach(0..<60, id: \.self) { m in
                            Text(String(format: "%02d 分", m)).tag(m)
                        }
                    }
                    .frame(width: 90)
                    Spacer()
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private func quickOffsetButton(_ label: String, minutes: Int) -> some View {
        Button(label) {
            fireDate = Date().addingTimeInterval(TimeInterval(minutes * 60))
        }
        .controlSize(.small)
    }

    private var strategySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("发送策略")
                .font(.subheadline.weight(.semibold))

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    Picker("多窗口顺序：", selection: $dispatchTab) {
                        ForEach(DispatchModeTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240)

                    if dispatchTab == .serial {
                        Stepper("间隔 \(serialDelaySeconds) 秒", value: $serialDelaySeconds, in: 0...300, step: 5)
                            .font(.caption.monospacedDigit())
                    }
                    Spacer()
                }

                Picker("投递方式：", selection: $deliveryMode) {
                    ForEach(DeliveryMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                if deliveryMode != .queueOnly {
                    Toggle("若走了无界面 CLI 续跑兜底，跑完后自动重新打开 ChatGPT 桌面端", isOn: $reopenChatGPTAfterFallback)
                        .font(.caption)
                }
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private var targetsSection: some View {
        let loadedSet = Set(viewModel.loadedThreads.map(\.id))

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("目标窗口与各自提示词 (\(targets.count))")
                    .font(.subheadline.weight(.semibold))
                Spacer()

                if !viewModel.loadedThreads.isEmpty {
                    Button {
                        addAllLoadedThreads()
                    } label: {
                        Label("添加全部已加载窗口 (\(viewModel.loadedThreads.count))", systemImage: "checkmark.circle")
                    }
                    .controlSize(.small)
                }

                Button {
                    showingThreadPicker.toggle()
                } label: {
                    Label("添加窗口", systemImage: "plus")
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .popover(isPresented: $showingThreadPicker, arrowEdge: .bottom) {
                    threadPickerPopover
                }
            }

            let hasUnloaded = targets.contains { !loadedSet.contains($0.threadId) }
            if hasUnloaded && deliveryMode != .cliResumeOnly {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.orange)
                    Text("标有橙点「未加载」的窗口建议先在 ChatGPT 桌面端左侧点击打开一次，确保到点时 codex queue 可即时消费。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
                .background(Color.orange.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if targets.isEmpty {
                VStack(spacing: 6) {
                    Text("尚未选择目标窗口")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("点击右上角「添加窗口」或「添加全部已加载窗口」，每个窗口都可以单独填写不同提示词。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                ForEach($targets) { $item in
                    targetEditorCard(item: $item, isLoaded: loadedSet.contains(item.threadId))
                }
            }
        }
    }

    private func targetEditorCard(item: Binding<EditableTarget>, isLoaded: Bool) -> some View {
        let content = item.wrappedValue.promptText
        let lineCount = max(1, content.components(separatedBy: .newlines).count)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(isLoaded ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(item.wrappedValue.threadName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(isLoaded ? "桌面端已加载" : "未加载")
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background((isLoaded ? Color.green : Color.orange).opacity(0.14))
                    .foregroundStyle(isLoaded ? .green : .orange)
                    .clipShape(RoundedRectangle(cornerRadius: 4))

                Spacer()

                Menu("套用模板") {
                    ForEach(viewModel.templates) { tpl in
                        Button(tpl.name) {
                            item.wrappedValue.promptText = tpl.content
                        }
                    }
                }
                .controlSize(.small)
                .frame(width: 96)

                Button(role: .destructive) {
                    targets.removeAll { $0.id == item.wrappedValue.id }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("移除此窗口")
            }

            TextEditor(text: item.promptText)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 84, maxHeight: 220)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 7))

            HStack {
                Text(item.wrappedValue.cwd)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Spacer()
                Text("\(lineCount) 行 · \(content.count) 字符")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var threadPickerPopover: some View {
        let alreadyIds = Set(targets.map(\.threadId))
        let candidates = viewModel.threads.filter { t in
            let q = pickerSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return t.name.lowercased().contains(q) || t.cwd.lowercased().contains(q)
        }.sorted { lhs, rhs in
            if lhs.isLoadedInDesktop != rhs.isLoadedInDesktop {
                return lhs.isLoadedInDesktop
            }
            return lhs.updatedAt > rhs.updatedAt
        }

        return VStack(spacing: 8) {
            TextField("搜索 Codex 窗口…", text: $pickerSearchText)
                .textFieldStyle(.roundedBorder)
            List(candidates) { thread in
                HStack(spacing: 8) {
                    Circle()
                        .fill(thread.isLoadedInDesktop ? Color.green : Color.orange.opacity(0.7))
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(thread.name)
                            .font(.subheadline)
                            .lineLimit(1)
                        Text(thread.shortCwd)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if alreadyIds.contains(thread.id) {
                        Text("已添加")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Button("添加") {
                            targets.append(EditableTarget(
                                threadId: thread.id,
                                threadName: thread.name,
                                cwd: thread.cwd,
                                reasoningEffort: thread.reasoningEffort,
                                promptText: "继续"
                            ))
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 420, height: 380)
    }

    // MARK: - Logic

    private func populateInitialState() {
        if let editing = context.editingTask {
            title = editing.title
            switch editing.schedule {
            case .once(let d):
                scheduleTab = .once
                fireDate = d > Date() ? d : Date().addingTimeInterval(1800)
            case .daily(let h, let m):
                scheduleTab = .daily
                repeatHour = h
                repeatMinute = m
            case .weekly(let w, let h, let m):
                scheduleTab = .weekly
                repeatWeekday = w
                repeatHour = h
                repeatMinute = m
            }
            switch editing.dispatchOrder {
            case .parallel:
                dispatchTab = .parallel
            case .serial(let sec):
                dispatchTab = .serial
                serialDelaySeconds = sec
            }
            deliveryMode = editing.deliveryMode
            reopenChatGPTAfterFallback = editing.reopenChatGPTAfterFallback
            targets = editing.targets.map { t in
                let full = viewModel.store.loadPrompt(fileName: t.promptFileName) ?? t.promptPreview
                return EditableTarget(
                    id: t.id,
                    threadId: t.threadId,
                    threadName: t.threadName,
                    cwd: t.cwd,
                    reasoningEffort: t.reasoningEffort,
                    promptText: full
                )
            }
        } else {
            if let initialDate = context.initialDate, initialDate > Date() {
                fireDate = initialDate
            } else if let limit = viewModel.usageLimit, limit.isFuture {
                fireDate = limit.recommendedResumeDate
            } else {
                fireDate = Date().addingTimeInterval(3600)
            }

            let defaultMsg = context.initialPromptText ?? "继续"
            if !context.initialThreads.isEmpty {
                targets = context.initialThreads.map { t in
                    EditableTarget(
                        threadId: t.id,
                        threadName: t.name,
                        cwd: t.cwd,
                        reasoningEffort: t.reasoningEffort,
                        promptText: defaultMsg
                    )
                }
            }
        }
    }

    private func addAllLoadedThreads() {
        let existing = Set(targets.map(\.threadId))
        for thread in viewModel.loadedThreads where !existing.contains(thread.id) {
            targets.append(EditableTarget(
                threadId: thread.id,
                threadName: thread.name,
                cwd: thread.cwd,
                reasoningEffort: thread.reasoningEffort,
                promptText: "继续"
            ))
        }
    }

    private func saveAndDismiss() {
        validationError = nil

        guard !targets.isEmpty else {
            validationError = "请至少添加一个目标 Codex 窗口。"
            return
        }
        for item in targets {
            if item.promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                validationError = "窗口「\(item.threadName)」的提示词不能为空。"
                return
            }
        }

        let schedule: ScheduleKind
        switch scheduleTab {
        case .once:
            guard fireDate > Date().addingTimeInterval(15) else {
                validationError = "单次定时时间必须在未来（至少晚于当前 15 秒）。"
                return
            }
            schedule = .once(fireDate)
        case .daily:
            schedule = .daily(hour: repeatHour, minute: repeatMinute)
        case .weekly:
            schedule = .weekly(weekday: repeatWeekday, hour: repeatHour, minute: repeatMinute)
        }

        let taskId = context.editingTask?.id ?? UUID()
        let finalTitle: String
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            finalTitle = trimmedTitle
        } else if targets.count == 1 {
            finalTitle = targets[0].threadName
        } else {
            finalTitle = "\(targets[0].threadName) 等 \(targets.count) 个窗口"
        }

        var savedTargets: [TaskTarget] = []
        var promptMap: [UUID: String] = [:]
        for item in targets {
            let fileName = viewModel.store.promptFileName(taskId: taskId, targetId: item.id)
            promptMap[item.id] = item.promptText
            savedTargets.append(TaskTarget(
                id: item.id,
                threadId: item.threadId,
                threadName: item.threadName,
                cwd: item.cwd,
                reasoningEffort: item.reasoningEffort,
                promptPreview: TaskStore.makePreview(from: item.promptText),
                promptFileName: fileName
            ))
        }

        let dispatchOrder: DispatchOrder = dispatchTab == .parallel ? .parallel : .serial(delaySeconds: serialDelaySeconds)
        let task = ScheduledTask(
            id: taskId,
            title: finalTitle,
            enabled: true,
            schedule: schedule,
            dispatchOrder: dispatchOrder,
            deliveryMode: deliveryMode,
            reopenChatGPTAfterFallback: reopenChatGPTAfterFallback,
            targets: savedTargets,
            createdAt: context.editingTask?.createdAt ?? Date(),
            lastRunAt: context.editingTask?.lastRunAt
        )

        viewModel.saveTask(task, promptsByTargetId: promptMap)
        dismiss()
    }

    private static func hhmm(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}
