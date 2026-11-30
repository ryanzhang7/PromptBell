import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PromptBellCore

private struct EditableTarget: Identifiable {
    let id: UUID
    var provider: ProviderID
    var kind: TargetKind
    var threadId: String
    var threadName: String
    var cwd: String
    var reasoningEffort: String
    var claudePermissionMode: ClaudePermissionMode
    var geminiApprovalMode: GeminiApprovalMode
    var customCommandTemplate: String
    var promptText: String

    init(
        id: UUID = UUID(),
        provider: ProviderID = .codex,
        kind: TargetKind = .existingSession,
        threadId: String = "",
        threadName: String,
        cwd: String,
        reasoningEffort: String = "max",
        claudePermissionMode: ClaudePermissionMode = .acceptEdits,
        geminiApprovalMode: GeminiApprovalMode = .autoEdit,
        customCommandTemplate: String = "",
        promptText: String = "继续"
    ) {
        self.id = id
        self.provider = provider
        self.kind = kind
        self.threadId = threadId
        self.threadName = threadName
        self.cwd = cwd
        self.reasoningEffort = reasoningEffort
        self.claudePermissionMode = claudePermissionMode
        self.geminiApprovalMode = geminiApprovalMode
        self.customCommandTemplate = customCommandTemplate
        self.promptText = promptText
    }
}

private enum ScheduleModeTab: String, CaseIterable, Identifiable {
    case once, daily, weekly
    var id: String { rawValue }
    func label(_ l: L10n) -> String {
        switch self {
        case .once: return l.t("单次定时", "One-time")
        case .daily: return l.t("每日重复", "Daily")
        case .weekly: return l.t("每周重复", "Weekly")
        }
    }
}

private enum DispatchModeTab: String, CaseIterable, Identifiable {
    case parallel, serial
    var id: String { rawValue }
    func label(_ l: L10n) -> String {
        switch self {
        case .parallel: return l.t("并行发送", "Parallel")
        case .serial: return l.t("串行发送", "Serial")
        }
    }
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
    @State private var repeatWeekday: Int = 2
    @State private var dispatchTab: DispatchModeTab = .parallel
    @State private var serialDelaySeconds: Int = 5
    @State private var deliveryMode: DeliveryMode = .queuePreferredWithFallback
    @State private var reopenChatGPTAfterFallback: Bool = true
    @State private var autoRetryOnLimit: Bool = true
    @State private var catchUpWindowMinutes: Int = 360
    @State private var targets: [EditableTarget] = []
    @State private var showingSessionPicker: Bool = false
    @State private var pickerProviderFilter: ProviderID? = nil
    @State private var pickerSearchText: String = ""
    @State private var validationError: String?

    private var l: L10n { viewModel.l10n }

    private var weekdayOptions: [(Int, String)] {
        l.isChinese
            ? [(2, "周一"), (3, "周二"), (4, "周三"), (5, "周四"), (6, "周五"), (7, "周六"), (1, "周日")]
            : [(2, "Mon"), (3, "Tue"), (4, "Wed"), (5, "Thu"), (6, "Fri"), (7, "Sat"), (1, "Sun")]
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(context.editingTask == nil
                    ? l.t("新建定时任务", "New Scheduled Task")
                    : l.t("编辑定时任务", "Edit Scheduled Task"))
                    .font(.title3.weight(.semibold))
                Spacer()
                Button(l.t("取消", "Cancel")) { dismiss() }
                Button(l.t("保存并启用", "Save & Enable")) { saveAndDismiss() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let err = validationError {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                            Text(err).font(.caption).foregroundStyle(.red)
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
        .frame(width: 820, height: 690)
        .onAppear(perform: populateInitialState)
    }

    private var basicInfoSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(l.t("任务名称", "Task Name"))
                .font(.subheadline.weight(.semibold))
            TextField(
                l.t("例如：额度恢复后自动继续（留空自动按目标命名）", "e.g., Resume after 5h limit (auto-named if blank)"),
                text: $title
            )
            .textFieldStyle(.roundedBorder)
        }
    }

    private var scheduleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(l.t("触发时间", "Schedule"))
                .font(.subheadline.weight(.semibold))

            Picker("", selection: $scheduleTab) {
                ForEach(ScheduleModeTab.allCases) { tab in
                    Text(tab.label(l)).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            switch scheduleTab {
            case .once:
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        ForEach(viewModel.activeUsageLimits, id: \.provider) { limit in
                            let rec = limit.recommendedResumeDate
                            Button {
                                fireDate = rec
                            } label: {
                                Label(
                                    l.t("\(limit.provider.displayName) +3分 (\(Self.hhmm(rec)))", "\(limit.provider.displayName) +3m (\(Self.hhmm(rec)))"),
                                    systemImage: "sparkles"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .controlSize(.small)
                        }
                        quickOffsetButton("+15m", minutes: 15)
                        quickOffsetButton("+30m", minutes: 30)
                        quickOffsetButton("+1h", minutes: 60)
                        quickOffsetButton("+2h", minutes: 120)
                        quickOffsetButton("+3h", minutes: 180)
                    }

                    DatePicker(
                        l.t("精确时间：", "Fire at:"),
                        selection: $fireDate,
                        in: Date()...,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .datePickerStyle(.field)
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            case .daily:
                HStack(spacing: 12) {
                    Text(l.t("每天", "Every day at"))
                    Picker("", selection: $repeatHour) {
                        ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d", h)).tag(h) }
                    }
                    .frame(width: 72)
                    Text(":")
                    Picker("", selection: $repeatMinute) {
                        ForEach(0..<60, id: \.self) { m in Text(String(format: "%02d", m)).tag(m) }
                    }
                    .frame(width: 72)
                    Spacer()
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            case .weekly:
                HStack(spacing: 12) {
                    Text(l.t("每周", "Every"))
                    Picker("", selection: $repeatWeekday) {
                        ForEach(weekdayOptions, id: \.0) { item in Text(item.1).tag(item.0) }
                    }
                    .frame(width: 90)
                    Picker("", selection: $repeatHour) {
                        ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d", h)).tag(h) }
                    }
                    .frame(width: 72)
                    Text(":")
                    Picker("", selection: $repeatMinute) {
                        ForEach(0..<60, id: \.self) { m in Text(String(format: "%02d", m)).tag(m) }
                    }
                    .frame(width: 72)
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
        let hasCodexExisting = targets.contains { $0.provider == .codex && $0.kind == .existingSession }

        return VStack(alignment: .leading, spacing: 10) {
            Text(l.t("调度与容错策略", "Delivery & Reliability"))
                .font(.subheadline.weight(.semibold))

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    Picker(l.t("多目标顺序：", "Order:"), selection: $dispatchTab) {
                        ForEach(DispatchModeTab.allCases) { tab in
                            Text(tab.label(l)).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240)

                    if dispatchTab == .serial {
                        Stepper(
                            l.t("间隔 \(serialDelaySeconds) 秒", "Delay \(serialDelaySeconds)s"),
                            value: $serialDelaySeconds,
                            in: 0...300,
                            step: 5
                        )
                        .font(.caption.monospacedDigit())
                    }
                    Spacer()
                }

                HStack(spacing: 18) {
                    Toggle(l.t("命中限额未解封时自动退避重试 (+2m → +5m → +10m)", "Auto backoff retry if still rate-limited (+2m → +5m → +10m)"), isOn: $autoRetryOnLimit)
                        .font(.caption)

                    Spacer()

                    if scheduleTab == .once {
                        Picker(l.t("睡眠补发窗口：", "Catch-up:"), selection: $catchUpWindowMinutes) {
                            Text(l.t("1 小时内", "1h")).tag(60)
                            Text(l.t("3 小时内", "3h")).tag(180)
                            Text(l.t("6 小时内", "6h")).tag(360)
                            Text(l.t("12 小时内", "12h")).tag(720)
                            Text(l.t("不限制", "Unlimited")).tag(0)
                        }
                        .controlSize(.small)
                        .frame(width: 190)
                    }
                }

                if hasCodexExisting {
                    Divider()
                    Picker(l.t("Codex 投递模式：", "Codex Mode:"), selection: $deliveryMode) {
                        ForEach(DeliveryMode.allCases) { mode in
                            Text(l.deliveryModeDisplay(mode)).tag(mode)
                        }
                    }
                    if deliveryMode != .queueOnly {
                        Toggle(l.t("若走了 Codex CLI 兜底，跑完后自动重开 ChatGPT 桌面端", "Reopen ChatGPT desktop app after CLI fallback"), isOn: $reopenChatGPTAfterFallback)
                            .font(.caption)
                    }
                }
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private var targetsSection: some View {
        let loadedCodexIds = Set(viewModel.loadedCodexSessions.map(\.sessionId))

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(l.t("目标与各自提示词 (\(targets.count))", "Targets & Prompts (\(targets.count))"))
                    .font(.subheadline.weight(.semibold))
                Spacer()

                if !viewModel.loadedCodexSessions.isEmpty {
                    Button {
                        addAllLoadedCodex()
                    } label: {
                        Label(
                            l.t("全选已加载 Codex (\(viewModel.loadedCodexSessions.count))", "All Loaded Codex (\(viewModel.loadedCodexSessions.count))"),
                            systemImage: "checkmark.circle"
                        )
                    }
                    .controlSize(.small)
                }

                Menu {
                    Button(l.t("新建 Codex 空白任务", "New Codex Task")) { addBlankTask(provider: .codex) }
                    Button(l.t("新建 Claude Code 空白任务", "New Claude Code Task")) { addBlankTask(provider: .claudeCode) }
                    Button(l.t("新建 Gemini CLI 空白任务", "New Gemini CLI Task")) { addBlankTask(provider: .geminiCLI) }
                    Divider()
                    Button(l.t("添加自定义命令模板", "Custom CLI Command")) { addCustomCommandTarget() }
                } label: {
                    Label(l.t("新建/自定义", "New / Custom"), systemImage: "terminal")
                }
                .controlSize(.small)

                Button {
                    showingSessionPicker.toggle()
                } label: {
                    Label(l.t("添加已有会话", "Add Session"), systemImage: "plus")
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .popover(isPresented: $showingSessionPicker, arrowEdge: .bottom) {
                    sessionPickerPopover
                }
            }

            if targets.isEmpty {
                VStack(spacing: 6) {
                    Text(l.t("尚未添加执行目标", "No targets added yet"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(l.t(
                        "可从 Codex / Claude Code / Gemini CLI 勾选已有会话，或点击「新建/自定义」安排全新定时任务。",
                        "Pick existing sessions from Codex / Claude Code / Gemini CLI, or add a new task / custom CLI command."
                    ))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                ForEach($targets) { $item in
                    targetEditorCard(
                        item: $item,
                        isLoadedCodex: item.provider == .codex && item.kind == .existingSession && loadedCodexIds.contains(item.threadId)
                    )
                }
            }
        }
    }

    private func targetEditorCard(item: Binding<EditableTarget>, isLoadedCodex: Bool) -> some View {
        let val = item.wrappedValue
        let lineCount = max(1, val.promptText.components(separatedBy: .newlines).count)
        let approxTokens = max(1, val.promptText.utf8.count / 3)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(val.provider.displayName)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(val.provider.brandColor.opacity(0.16))
                    .foregroundStyle(val.provider.brandColor)
                    .clipShape(RoundedRectangle(cornerRadius: 4))

                if val.kind == .existingSession {
                    Text(val.threadName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if val.provider == .codex {
                        Text(isLoadedCodex ? l.t("桌面已加载", "Loaded") : l.t("未加载", "Unloaded"))
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background((isLoadedCodex ? Color.green : Color.orange).opacity(0.14))
                            .foregroundStyle(isLoadedCodex ? .green : .orange)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                } else {
                    TextField(l.t("目标名称", "Target title"), text: item.threadName)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                    Text(val.kind == .newTask ? l.t("新建任务", "New Task") : l.t("自定义命令", "Custom CLI"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Menu(l.t("套用模板", "Templates")) {
                    ForEach(viewModel.templates) { tpl in
                        Button(tpl.name) { item.wrappedValue.promptText = tpl.content }
                    }
                    Divider()
                    Button(l.t("从文件导入 (.md/.txt)…", "Import from File…")) {
                        importPromptFile(into: item)
                    }
                    Button(l.t("将当前正文存为新模板", "Save Current as Template")) {
                        savePromptAsTemplate(title: val.threadName, content: val.promptText)
                    }
                    .disabled(val.promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .controlSize(.small)
                .frame(width: 98)

                Button(role: .destructive) {
                    targets.removeAll { $0.id == val.id }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }

            // 工作目录选择（新任务/自定义命令）与 Provider 专属权限选单
            HStack(spacing: 10) {
                if val.kind != .existingSession {
                    TextField(l.t("工作目录路径", "Working directory"), text: item.cwd)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                    Button(l.t("选择目录…", "Browse…")) {
                        chooseDirectory(into: item)
                    }
                    .controlSize(.small)
                } else {
                    Text(val.cwd)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }

                if val.provider == .claudeCode {
                    Picker(l.t("权限：", "Permission:"), selection: item.claudePermissionMode) {
                        ForEach(ClaudePermissionMode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .controlSize(.small)
                    .frame(width: 205)
                } else if val.provider == .geminiCLI {
                    Picker(l.t("审批：", "Approval:"), selection: item.geminiApprovalMode) {
                        ForEach(GeminiApprovalMode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .controlSize(.small)
                    .frame(width: 180)
                }
            }

            if val.kind == .customCommand {
                VStack(alignment: .leading, spacing: 3) {
                    TextField(
                        l.t("命令模板，例如：opencode run -f {prompt_file}", "Command template, e.g., opencode run -f {prompt_file}"),
                        text: item.customCommandTemplate
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                    Text(l.t(
                        "支持占位符 {prompt_file}、{cwd}、{session_id}（通过环境变量安全传入，避免多行引号转义问题）",
                        "Placeholders: {prompt_file}, {cwd}, {session_id} (safely passed via env vars)"
                    ))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                }
            }

            TextEditor(text: item.promptText)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 88, maxHeight: 220)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 7))

            HStack {
                if val.provider == .codex && val.kind == .existingSession && !isLoadedCodex {
                    Button(l.t("点此在桌面端激活该窗口", "Activate in Codex Desktop")) {
                        _ = viewModel.registry.codex.openSessionInDesktop(sessionId: val.threadId)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { viewModel.refreshAll() }
                    }
                    .controlSize(.mini)
                }
                Spacer()
                Text(l.t("\(lineCount) 行 · \(val.promptText.count) 字符 · ~\(approxTokens) tok", "\(lineCount) lines · \(val.promptText.count) chars · ~\(approxTokens) tok"))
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

    private var sessionPickerPopover: some View {
        let alreadyKeys = Set(targets.map { "\($0.provider.rawValue)::\($0.threadId)" })
        let candidates = viewModel.sessions.filter { s in
            if let f = pickerProviderFilter, s.provider != f { return false }
            let q = pickerSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return s.name.lowercased().contains(q) || s.cwd.lowercased().contains(q)
        }

        return VStack(spacing: 8) {
            Picker("", selection: $pickerProviderFilter) {
                Text(l.t("全部", "All")).tag(ProviderID?.none)
                Text("Codex").tag(ProviderID?.some(.codex))
                Text("Claude").tag(ProviderID?.some(.claudeCode))
                Text("Gemini").tag(ProviderID?.some(.geminiCLI))
            }
            .pickerStyle(.segmented)

            TextField(l.t("搜索窗口或目录…", "Search session or path…"), text: $pickerSearchText)
                .textFieldStyle(.roundedBorder)

            List(candidates) { session in
                HStack(spacing: 8) {
                    Circle()
                        .fill(session.provider == .codex
                            ? (session.isLoadedInDesktop ? Color.green : Color.orange.opacity(0.75))
                            : session.provider.brandColor)
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(session.provider.displayName)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(session.provider.brandColor)
                            Text(session.name)
                                .font(.subheadline)
                                .lineLimit(1)
                        }
                        Text(session.shortCwd)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if alreadyKeys.contains(session.id) {
                        Text(l.t("已添加", "Added"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Button(l.t("添加", "Add")) {
                            targets.append(EditableTarget(
                                provider: session.provider,
                                kind: .existingSession,
                                threadId: session.sessionId,
                                threadName: session.name,
                                cwd: session.cwd,
                                reasoningEffort: session.reasoningEffort.isEmpty ? "max" : session.reasoningEffort,
                                promptText: l.isChinese ? "继续" : "Continue"
                            ))
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 460, height: 420)
    }

    // MARK: - Helpers

    private func populateInitialState() {
        if let editing = context.editingTask {
            title = editing.title
            switch editing.schedule {
            case .once(let d):
                scheduleTab = .once
                fireDate = d > Date() ? d : Date().addingTimeInterval(1800)
            case .daily(let h, let m):
                scheduleTab = .daily; repeatHour = h; repeatMinute = m
            case .weekly(let w, let h, let m):
                scheduleTab = .weekly; repeatWeekday = w; repeatHour = h; repeatMinute = m
            }
            switch editing.dispatchOrder {
            case .parallel: dispatchTab = .parallel
            case .serial(let sec): dispatchTab = .serial; serialDelaySeconds = sec
            }
            deliveryMode = editing.deliveryMode
            reopenChatGPTAfterFallback = editing.reopenChatGPTAfterFallback
            autoRetryOnLimit = editing.retryPolicy.enabled
            catchUpWindowMinutes = editing.catchUpWindowMinutes
            targets = editing.targets.map { t in
                let full = viewModel.store.loadPrompt(fileName: t.promptFileName) ?? t.promptPreview
                return EditableTarget(
                    id: t.id,
                    provider: t.provider,
                    kind: t.kind,
                    threadId: t.threadId,
                    threadName: t.threadName,
                    cwd: t.cwd,
                    reasoningEffort: t.reasoningEffort,
                    claudePermissionMode: t.claudePermissionMode,
                    geminiApprovalMode: t.geminiApprovalMode,
                    customCommandTemplate: t.customCommandTemplate,
                    promptText: full
                )
            }
        } else {
            if let initialDate = context.initialDate, initialDate > Date() {
                fireDate = initialDate
            } else if let limit = viewModel.primaryFutureLimit {
                fireDate = limit.recommendedResumeDate
            } else {
                fireDate = Date().addingTimeInterval(3600)
            }

            let defaultMsg = context.initialPromptText ?? (l.isChinese ? "继续" : "Continue")
            if !context.initialSessions.isEmpty {
                targets = context.initialSessions.map { s in
                    EditableTarget(
                        provider: s.provider,
                        kind: .existingSession,
                        threadId: s.sessionId,
                        threadName: s.name,
                        cwd: s.cwd,
                        reasoningEffort: s.reasoningEffort.isEmpty ? "max" : s.reasoningEffort,
                        promptText: defaultMsg
                    )
                }
            } else if let blankProvider = context.startWithNewBlankTaskProvider {
                if blankProvider == .customCommand {
                    addCustomCommandTarget()
                } else {
                    addBlankTask(provider: blankProvider)
                }
            }
        }
    }

    private func addAllLoadedCodex() {
        let existing = Set(targets.filter { $0.provider == .codex }.map(\.threadId))
        for s in viewModel.loadedCodexSessions where !existing.contains(s.sessionId) {
            targets.append(EditableTarget(
                provider: .codex,
                kind: .existingSession,
                threadId: s.sessionId,
                threadName: s.name,
                cwd: s.cwd,
                reasoningEffort: s.reasoningEffort.isEmpty ? "max" : s.reasoningEffort,
                promptText: l.isChinese ? "继续" : "Continue"
            ))
        }
    }

    private func addBlankTask(provider: ProviderID) {
        let defaultDir = FileManager.default.homeDirectoryForCurrentUser.path
        targets.append(EditableTarget(
            provider: provider,
            kind: .newTask,
            threadId: "",
            threadName: "\(provider.displayName) \(l.t("定时任务", "Task"))",
            cwd: defaultDir,
            promptText: ""
        ))
    }

    private func addCustomCommandTarget() {
        let defaultDir = FileManager.default.homeDirectoryForCurrentUser.path
        targets.append(EditableTarget(
            provider: .customCommand,
            kind: .customCommand,
            threadId: "",
            threadName: l.t("自定义 CLI 任务", "Custom CLI Task"),
            cwd: defaultDir,
            customCommandTemplate: "cat {prompt_file}",
            promptText: ""
        ))
    }

    private func chooseDirectory(into binding: Binding<EditableTarget>) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            binding.wrappedValue.cwd = url.path
        }
    }

    private func importPromptFile(into binding: Binding<EditableTarget>) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.plainText, .utf8PlainText, .text]
        if panel.runModal() == .OK, let url = panel.url,
           let content = try? String(contentsOf: url, encoding: .utf8) {
            binding.wrappedValue.promptText = content
        }
    }

    private func savePromptAsTemplate(title: String, content: String) {
        let tpl = PromptTemplate(name: title.isEmpty ? "Template" : title, content: content)
        viewModel.saveTemplate(tpl)
    }

    private func saveAndDismiss() {
        validationError = nil

        guard !targets.isEmpty else {
            validationError = l.t("请至少添加一个执行目标。", "Please add at least one target.")
            return
        }
        for item in targets {
            if item.promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                validationError = l.t("目标「\(item.threadName)」的提示词不能为空。", "Prompt for \"\(item.threadName)\" cannot be empty.")
                return
            }
            if item.kind == .customCommand && item.customCommandTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                validationError = l.t("自定义命令模板不能为空。", "Custom command template cannot be empty.")
                return
            }
        }

        let schedule: ScheduleKind
        switch scheduleTab {
        case .once:
            guard fireDate > Date().addingTimeInterval(15) else {
                validationError = l.t("单次时间必须在未来（至少晚于当前 15 秒）。", "Fire time must be at least 15 seconds in the future.")
                return
            }
            schedule = .once(fireDate)
        case .daily:
            schedule = .daily(hour: repeatHour, minute: repeatMinute)
        case .weekly:
            schedule = .weekly(weekday: repeatWeekday, hour: repeatHour, minute: repeatMinute)
        }

        let taskId = context.editingTask?.id ?? UUID()
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle: String
        if !trimmedTitle.isEmpty {
            finalTitle = trimmedTitle
        } else if targets.count == 1 {
            finalTitle = targets[0].threadName
        } else {
            finalTitle = l.t("\(targets[0].threadName) 等 \(targets.count) 个目标", "\(targets[0].threadName) +\(targets.count - 1)")
        }

        var savedTargets: [TaskTarget] = []
        var promptMap: [UUID: String] = [:]
        for item in targets {
            let fileName = viewModel.store.promptFileName(taskId: taskId, targetId: item.id)
            promptMap[item.id] = item.promptText
            savedTargets.append(TaskTarget(
                id: item.id,
                provider: item.provider,
                kind: item.kind,
                threadId: item.threadId,
                threadName: item.threadName,
                cwd: item.cwd,
                reasoningEffort: item.reasoningEffort,
                claudePermissionMode: item.claudePermissionMode,
                geminiApprovalMode: item.geminiApprovalMode,
                customCommandTemplate: item.customCommandTemplate,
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
            retryPolicy: RetryPolicy(enabled: autoRetryOnLimit, backoffMinutes: [2, 5, 10]),
            catchUpWindowMinutes: catchUpWindowMinutes,
            targets: savedTargets,
            createdAt: context.editingTask?.createdAt ?? Date(),
            lastRunAt: context.editingTask?.lastRunAt
        )

        viewModel.saveTask(task, promptsByTargetId: promptMap)
        dismiss()
    }

    private static func hhmm(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: date)
    }
}
