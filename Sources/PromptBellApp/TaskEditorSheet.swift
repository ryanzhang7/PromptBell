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

private enum ScheduleModeTab: String, CaseIterable, Identifiable, Hashable {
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

private enum DispatchModeTab: String, CaseIterable, Identifiable, Hashable {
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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
    @State private var autoLaunchCodexDesktop: Bool = true
    @State private var reopenChatGPTAfterFallback: Bool = true
    @State private var autoRetryOnLimit: Bool = true
    @State private var catchUpWindowMinutes: Int = 360
    @State private var showAdvancedStrategy: Bool = false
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

    private var quickPromptSnippets: [(label: String, text: String)] {
        l.isChinese
            ? [
                ("继续", "继续"),
                ("总结并推进下一步", "请先简短总结当前已完成进度，然后继续推进剩余任务。"),
                ("先跑测试再修复", "请先运行测试与静态检查，定位所有失败项并逐一修复后汇报结果。")
            ]
            : [
                ("Continue", "Continue"),
                ("Summarize & Next", "Briefly summarize progress so far, then continue executing the remaining steps."),
                ("Test & Fix", "Run tests and static analysis first, fix any failures, and report verified results.")
            ]
    }

    public var body: some View {
        VStack(spacing: 0) {
            // 顶部标题与操作栏
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.editingTask == nil
                        ? l.t("新建定时任务", "New Scheduled Task")
                        : l.t("编辑定时任务", "Edit Scheduled Task"))
                        .font(.title3.weight(.semibold))
                    Text(l.t("按 ⌘S 快速保存启用 · Esc 取消", "Press ⌘S to save & enable · Esc to cancel"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button(l.t("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(l.t("保存并启用", "Save & Enable")) { saveAndDismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)

            Divider().opacity(0.6)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let err = validationError {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                            Text(err).font(.caption.weight(.medium)).foregroundStyle(.red)
                            Spacer()
                            Button { withAnimation(DS.Motion.snappy) { validationError = nil } } label: {
                                Image(systemName: "xmark").font(.caption2)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(11)
                        .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.red.opacity(0.28), lineWidth: 1))
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    basicInfoSection
                    scheduleSection
                    targetsSection
                    collapsibleStrategySection
                }
                .padding(22)
            }
        }
        .frame(width: 850, height: 720)
        .onAppear(perform: populateInitialState)
    }

    // MARK: - Basic Info

    private var basicInfoSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(l.t("任务名称", "Task Name"))
                .font(.subheadline.weight(.semibold))
            TextField(
                l.t("例如：额度恢复后自动继续（留空将自动按目标命名）", "e.g., Resume after 5h limit (auto-named if blank)"),
                text: $title
            )
            .textFieldStyle(.roundedBorder)
        }
    }

    // MARK: - Humanized Schedule Section

    private var scheduleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(l.t("触发时间", "Schedule"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                SlidingSegmentedControl(
                    options: ScheduleModeTab.allCases,
                    selection: $scheduleTab
                ) { tab in tab.label(l) }
            }

            ElevatedCard(cornerRadius: 12, padding: 14, hoverLift: false) {
                switch scheduleTab {
                case .once:
                    VStack(alignment: .leading, spacing: 12) {
                        // 智能推荐 + 常用时间快捷片
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 7) {
                                // 优先展示 Codex 遥测/限额推荐重置时间
                                if let rec = recommendedQuotaDate {
                                    Button {
                                        withAnimation(DS.Motion.snappy) { fireDate = rec }
                                    } label: {
                                        Label(
                                            l.t("额度重置 +3分 (\(Self.hhmm(rec)))", "Quota +3m (\(Self.hhmm(rec)))"),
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
                                quickPresetClockButton(l.t("今晚 23:00", "Tonight 23:00"), hour: 23, minute: 0)
                                quickPresetClockButton(l.t("明早 08:00", "Tomorrow 08:00"), hour: 8, minute: 0, forceTomorrowIfPast: true)
                            }
                        }

                        HStack(spacing: 14) {
                            DatePicker(
                                l.t("精确时间：", "Fire at:"),
                                selection: $fireDate,
                                in: Date()...,
                                displayedComponents: [.date, .hourAndMinute]
                            )
                            .datePickerStyle(.field)

                            Spacer()

                            // 实时自然语言预览胶囊（杜绝选错日期/上下午）
                            HStack(spacing: 6) {
                                Image(systemName: "clock.badge.checkmark")
                                    .foregroundStyle(Color.accentColor)
                                Text(l.t(
                                    "将在 \(l.countdown(fireDate, now: viewModel.now)) · \(l.friendlyDateTime(fireDate, now: viewModel.now)) 触发",
                                    "Fires \(l.countdown(fireDate, now: viewModel.now)) · \(l.friendlyDateTime(fireDate, now: viewModel.now))"
                                ))
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Color.accentColor)
                                .contentTransition(.numericText())
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.accentColor.opacity(0.10), in: Capsule())
                        }
                    }

                case .daily:
                    HStack(spacing: 12) {
                        Text(l.t("每天", "Every day at")).font(.subheadline)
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
                        if let next = ScheduleKind.daily(hour: repeatHour, minute: repeatMinute).nextFireDate(after: viewModel.now) {
                            StatusPill(
                                l.t("下次：\(l.friendlyDateTime(next, now: viewModel.now))", "Next: \(l.friendlyDateTime(next, now: viewModel.now))"),
                                color: .accentColor,
                                icon: "clock"
                            )
                        }
                    }

                case .weekly:
                    HStack(spacing: 12) {
                        Text(l.t("每周", "Every")).font(.subheadline)
                        Picker("", selection: $repeatWeekday) {
                            ForEach(weekdayOptions, id: \.0) { item in Text(item.1).tag(item.0) }
                        }
                        .frame(width: 92)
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
                        if let next = ScheduleKind.weekly(weekday: repeatWeekday, hour: repeatHour, minute: repeatMinute).nextFireDate(after: viewModel.now) {
                            StatusPill(
                                l.t("下次：\(l.friendlyDateTime(next, now: viewModel.now))", "Next: \(l.friendlyDateTime(next, now: viewModel.now))"),
                                color: .accentColor,
                                icon: "clock"
                            )
                        }
                    }
                }
            }
        }
    }

    private var recommendedQuotaDate: Date? {
        if let lim = viewModel.primaryFutureLimit {
            return lim.recommendedResumeDate
        }
        if let rec = viewModel.codexQuota?.recommendedResumeDate(at: viewModel.now) {
            return rec
        }
        return nil
    }

    private func quickOffsetButton(_ label: String, minutes: Int) -> some View {
        Button(label) {
            withAnimation(DS.Motion.snappy) {
                fireDate = Date().addingTimeInterval(TimeInterval(minutes * 60))
            }
        }
        .controlSize(.small)
    }

    private func quickPresetClockButton(_ label: String, hour: Int, minute: Int, forceTomorrowIfPast: Bool = false) -> some View {
        Button(label) {
            let cal = Calendar.current
            var comps = cal.dateComponents([.year, .month, .day], from: Date())
            comps.hour = hour
            comps.minute = minute
            comps.second = 0
            if var candidate = cal.date(from: comps) {
                if candidate <= Date().addingTimeInterval(60) || (forceTomorrowIfPast && candidate <= Date()) {
                    candidate = cal.date(byAdding: .day, value: 1, to: candidate) ?? candidate
                }
                withAnimation(DS.Motion.snappy) {
                    fireDate = candidate
                }
            }
        }
        .controlSize(.small)
    }

    // MARK: - Targets & Prompts Section (Primary Focus)

    private var targetsSection: some View {
        let loadedCodexIds = Set(viewModel.loadedCodexSessions.map(\.sessionId))

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(l.t("目标与提示词 (\(targets.count))", "Targets & Prompts (\(targets.count))"))
                    .font(.subheadline.weight(.semibold))
                Spacer()

                if !viewModel.loadedCodexSessions.isEmpty {
                    Button {
                        withAnimation(DS.Motion.smooth) { addAllLoadedCodex() }
                    } label: {
                        Label(
                            l.t("全选已加载 Codex (\(viewModel.loadedCodexSessions.count))", "All Loaded Codex (\(viewModel.loadedCodexSessions.count))"),
                            systemImage: "checkmark.circle"
                        )
                    }
                    .controlSize(.small)
                }

                Menu {
                    Button(l.t("新建 Codex 空白任务", "New Codex Task")) {
                        withAnimation(DS.Motion.smooth) { addBlankTask(provider: .codex) }
                    }
                    Button(l.t("新建 Claude Code 空白任务", "New Claude Code Task")) {
                        withAnimation(DS.Motion.smooth) { addBlankTask(provider: .claudeCode) }
                    }
                    Button(l.t("新建 Gemini CLI 空白任务", "New Gemini CLI Task")) {
                        withAnimation(DS.Motion.smooth) { addBlankTask(provider: .geminiCLI) }
                    }
                    Divider()
                    Button(l.t("添加自定义命令模板", "Custom CLI Command")) {
                        withAnimation(DS.Motion.smooth) { addCustomCommandTarget() }
                    }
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

            // 多目标一键统一套用提示词工具栏
            if targets.count >= 2 {
                HStack(spacing: 8) {
                    Image(systemName: "wand.and.stars")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                    Text(l.t("批量应用到全部 \(targets.count) 个目标：", "Apply to all \(targets.count) targets:"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    ForEach(quickPromptSnippets, id: \.label) { snippet in
                        Button(snippet.label) {
                            applyPromptToAllTargets(snippet.text)
                        }
                        .controlSize(.mini)
                    }

                    Menu(l.t("套用模板…", "Template…")) {
                        ForEach(viewModel.templates) { tpl in
                            Button(tpl.name) { applyPromptToAllTargets(tpl.content) }
                        }
                    }
                    .controlSize(.mini)
                    .frame(width: 92)

                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if targets.isEmpty {
                ElevatedCard(cornerRadius: 12, padding: 26, hoverLift: false) {
                    VStack(spacing: 8) {
                        Image(systemName: "tray.and.arrow.down")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text(l.t("尚未添加执行目标", "No targets added yet"))
                            .font(.subheadline.weight(.medium))
                        Text(l.t(
                            "点击上方「添加已有会话」从 Codex / Claude Code / Gemini CLI 勾选窗口，或点击「新建/自定义」安排新任务。",
                            "Pick existing sessions via \"Add Session\", or create a brand-new / custom CLI task."
                        ))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                ForEach(Array(targets.enumerated()), id: \.element.id) { index, item in
                    targetEditorCard(
                        index: index,
                        item: Binding(
                            get: { targets[index] },
                            set: { targets[index] = $0 }
                        ),
                        isLoadedCodex: item.provider == .codex && item.kind == .existingSession && loadedCodexIds.contains(item.threadId)
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }
            }
        }
        .animation(DS.Motion.smooth, value: targets.count)
    }

    private func targetEditorCard(index: Int, item: Binding<EditableTarget>, isLoadedCodex: Bool) -> some View {
        let val = item.wrappedValue
        let lineCount = max(1, val.promptText.components(separatedBy: .newlines).count)
        let approxTokens = max(1, val.promptText.utf8.count / 3)

        return ElevatedCard(cornerRadius: 12, padding: 13, hoverLift: false) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    if dispatchTab == .serial && targets.count > 1 {
                        Text("#\(index + 1)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }

                    StatusPill(val.provider.displayName, color: val.provider.brandColor)

                    if val.kind == .existingSession {
                        Text(val.threadName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if val.provider == .codex {
                            StatusPill(
                                isLoadedCodex ? l.t("桌面已加载", "Loaded") : l.t("未加载", "Unloaded"),
                                color: isLoadedCodex ? .green : .orange
                            )
                        }
                    } else {
                        TextField(l.t("目标名称", "Target title"), text: item.threadName)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 220)
                        StatusPill(val.kind == .newTask ? l.t("新建任务", "New Task") : l.t("自定义命令", "Custom CLI"), color: .secondary)
                    }

                    Spacer()

                    // 串行模式支持快捷调整顺序
                    if targets.count > 1 {
                        HoverIconButton(systemImage: "chevron.up", tint: .secondary, helpText: l.t("上移", "Move Up"), size: 22) {
                            guard index > 0 else { return }
                            withAnimation(DS.Motion.snappy) { targets.swapAt(index, index - 1) }
                        }
                        .disabled(index == 0)
                        .opacity(index == 0 ? 0.35 : 1)

                        HoverIconButton(systemImage: "chevron.down", tint: .secondary, helpText: l.t("下移", "Move Down"), size: 22) {
                            guard index < targets.count - 1 else { return }
                            withAnimation(DS.Motion.snappy) { targets.swapAt(index, index + 1) }
                        }
                        .disabled(index == targets.count - 1)
                        .opacity(index == targets.count - 1 ? 0.35 : 1)
                    }

                    Menu(l.t("模板", "Templates")) {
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
                    .frame(width: 82)

                    HoverIconButton(systemImage: "trash", tint: .red, helpText: l.t("移除目标", "Remove Target"), size: 24) {
                        withAnimation(DS.Motion.snappy) {
                            targets.removeAll { $0.id == val.id }
                        }
                    }
                }

                // 工作目录与 Provider 专属参数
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
                    .frame(minHeight: 86, maxHeight: 220)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.Radius.inner, style: .continuous)
                            .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.inner, style: .continuous))

                HStack(spacing: 6) {
                    ForEach(quickPromptSnippets, id: \.label) { snippet in
                        Button(snippet.label) {
                            item.wrappedValue.promptText = snippet.text
                        }
                        .controlSize(.mini)
                        .buttonStyle(.bordered)
                    }

                    if val.provider == .codex && val.kind == .existingSession && !isLoadedCodex {
                        Button(l.t("激活桌面窗口", "Activate")) {
                            _ = viewModel.registry.codex.openSessionInDesktop(sessionId: val.threadId)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { viewModel.refreshAll() }
                        }
                        .controlSize(.mini)
                    }

                    Spacer()

                    Text(l.t("\(lineCount) 行 · \(val.promptText.count) 字符 · ~\(approxTokens) tok", "\(lineCount)L · \(val.promptText.count)c · ~\(approxTokens) tok"))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    // MARK: - Collapsible Advanced Strategy Section

    private var collapsibleStrategySection: some View {
        let hasCodexExisting = targets.contains { $0.provider == .codex && $0.kind == .existingSession }

        return ElevatedCard(cornerRadius: 12, padding: 13, hoverLift: false) {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    withAnimation(reduceMotion ? nil : DS.Motion.snappy) {
                        showAdvancedStrategy.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(showAdvancedStrategy ? 90 : 0))
                        Text(l.t("高级调度与容错策略", "Delivery & Reliability Options"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        // 折叠态策略摘要胶囊
                        HStack(spacing: 5) {
                            StatusPill(dispatchTab.label(l), color: .secondary)
                            if autoRetryOnLimit {
                                StatusPill(l.t("自动退避重试", "Auto-Retry"), color: .orange)
                            }
                            if hasCodexExisting {
                                StatusPill(l.deliveryModeShort(deliveryMode), color: ProviderID.codex.brandColor)
                                if autoLaunchCodexDesktop && deliveryMode != .cliResumeOnly {
                                    StatusPill(l.t("自动拉起桌面端", "Auto-Launch"), color: .green)
                                }
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showAdvancedStrategy {
                    Divider().opacity(0.55)

                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 14) {
                            Text(l.t("多目标顺序：", "Order:"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            SlidingSegmentedControl(
                                options: DispatchModeTab.allCases,
                                selection: $dispatchTab
                            ) { tab in tab.label(l) }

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
                            Toggle(
                                l.t("命中限额未解封时自动退避重试 (+2m → +5m → +10m)", "Auto backoff retry if still rate-limited (+2m → +5m → +10m)"),
                                isOn: $autoRetryOnLimit
                            )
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
                            Divider().opacity(0.5)
                            Picker(l.t("Codex 投递模式：", "Codex Mode:"), selection: $deliveryMode) {
                                ForEach(DeliveryMode.allCases) { mode in
                                    Text(l.deliveryModeDisplay(mode)).tag(mode)
                                }
                            }
                            if deliveryMode != .cliResumeOnly {
                                Toggle(
                                    l.t("桌面端未运行时自动拉起 Codex，等就绪并激活对应窗口后再下发（可实时看着跑）", "Auto-launch Codex Desktop if closed, wait until ready, activate target windows & deliver live"),
                                    isOn: $autoLaunchCodexDesktop
                                )
                                .font(.caption)
                            }
                            if deliveryMode == .queuePreferredWithFallback {
                                Toggle(
                                    l.t("若桌面端拉起失败走了 CLI 兜底，跑完后自动重开桌面端", "Reopen Codex desktop app after CLI fallback"),
                                    isOn: $reopenChatGPTAfterFallback
                                )
                                .font(.caption)
                            }
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    // MARK: - Session Picker Popover

    private var sessionPickerPopover: some View {
        let alreadyKeys = Set(targets.map { "\($0.provider.rawValue)::\($0.threadId)" })
        let candidates = viewModel.sessions.filter { s in
            if let f = pickerProviderFilter, s.provider != f { return false }
            let q = pickerSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return s.name.lowercased().contains(q) || s.cwd.lowercased().contains(q)
        }

        return VStack(spacing: 8) {
            SlidingSegmentedControl(
                options: [ProviderID?.none, .some(.codex), .some(.claudeCode), .some(.geminiCLI)],
                selection: $pickerProviderFilter
            ) { opt in
                switch opt {
                case .none: return l.t("全部", "All")
                case .some(.codex): return "Codex"
                case .some(.claudeCode): return "Claude"
                case .some(.geminiCLI): return "Gemini"
                case .some(.customCommand): return "CLI"
                }
            }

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
                        StatusPill(l.t("已添加", "Added"), color: .green)
                    } else {
                        Button(l.t("添加", "Add")) {
                            withAnimation(DS.Motion.snappy) {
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
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 470, height: 430)
    }

    // MARK: - Helpers

    private func applyPromptToAllTargets(_ text: String) {
        for idx in targets.indices {
            targets[idx].promptText = text
        }
    }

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
            case .serial(let sec): dispatchTab = .serial; serialDelaySeconds = sec; showAdvancedStrategy = true
            }
            deliveryMode = editing.deliveryMode
            autoLaunchCodexDesktop = editing.autoLaunchCodexDesktop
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
            } else if let rec = recommendedQuotaDate {
                fireDate = rec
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
        withAnimation(DS.Motion.snappy) { validationError = nil }

        guard !targets.isEmpty else {
            withAnimation(DS.Motion.snappy) {
                validationError = l.t("请至少添加一个执行目标。", "Please add at least one target.")
            }
            return
        }
        for item in targets {
            if item.promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                withAnimation(DS.Motion.snappy) {
                    validationError = l.t("目标「\(item.threadName)」的提示词不能为空。", "Prompt for \"\(item.threadName)\" cannot be empty.")
                }
                return
            }
            if item.kind == .customCommand && item.customCommandTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                withAnimation(DS.Motion.snappy) {
                    validationError = l.t("自定义命令模板不能为空。", "Custom command template cannot be empty.")
                }
                return
            }
        }

        let schedule: ScheduleKind
        switch scheduleTab {
        case .once:
            guard fireDate > Date().addingTimeInterval(15) else {
                withAnimation(DS.Motion.snappy) {
                    validationError = l.t("单次时间必须在未来（至少晚于当前 15 秒）。", "Fire time must be at least 15 seconds in the future.")
                }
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

        let dispatch: DispatchOrder = dispatchTab == .parallel ? .parallel : .serial(delaySeconds: serialDelaySeconds)
        let task = ScheduledTask(
            id: taskId,
            title: finalTitle,
            enabled: true,
            schedule: schedule,
            dispatchOrder: dispatch,
            deliveryMode: deliveryMode,
            autoLaunchCodexDesktop: autoLaunchCodexDesktop,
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
