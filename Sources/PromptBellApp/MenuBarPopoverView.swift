import SwiftUI
import AppKit
import PromptBellCore

public struct MenuBarPopoverView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var confirmingRunTaskId: UUID? = nil
    @State private var hoveredProvider: ProviderID? = nil

    let onOpenDashboard: () -> Void
    let onQuit: () -> Void

    private var l: L10n { viewModel.l10n }

    public var body: some View {
        VStack(spacing: 0) {
            headerSection
            providerStrip
            Divider().opacity(0.6)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let snap = viewModel.codexQuota,
                       snap.effectivePrimaryRemainingPercent(at: viewModel.now) != nil || snap.secondaryWindow != nil {
                        codexMiniQuotaCard(snap)
                    }

                    ForEach(viewModel.activeUsageLimits.filter { $0.provider != .codex }, id: \.provider) { limit in
                        usageLimitCard(limit)
                    }

                    if let firstTask = viewModel.activeTasks.first {
                        nextUpHeroCard(firstTask)
                    }

                    let remainingTasks = Array(viewModel.activeTasks.dropFirst())
                    if !remainingTasks.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(l.t("后续排队任务 (\(remainingTasks.count))", "Queued Next (\(remainingTasks.count))"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ForEach(Array(remainingTasks.enumerated()), id: \.element.id) { idx, task in
                                popoverTaskRow(task)
                                    .staggeredAppear(index: idx)
                            }
                        }
                    } else if viewModel.activeTasks.isEmpty {
                        emptyTasksCard
                    }
                }
                .padding(14)
            }

            Divider().opacity(0.6)
            footerSection
        }
        .frame(width: 420, height: 556)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text("PromptBell")
                        .font(.headline.weight(.semibold))
                    PulsingStatusDot(
                        color: viewModel.sleepAssertionActive ? .blue : .secondary.opacity(0.5),
                        isActive: viewModel.sleepAssertionActive,
                        size: 6.5
                    )
                }
                HStack(spacing: 6) {
                    Text(
                        viewModel.sleepAssertionActive
                            ? l.t("防休眠守护中", "Sleep Prevented")
                            : l.t("防休眠待机", "Idle Normal")
                    )
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(viewModel.sleepAssertionActive ? .blue : .secondary)

                    Text("·")
                        .foregroundStyle(.tertiary)

                    Text(l.t("桌面活跃 \(viewModel.loadedCodexSessions.count)", "\(viewModel.loadedCodexSessions.count) active"))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()

            HoverIconButton(
                systemImage: "gauge.with.dots.needle.67percent",
                tint: .secondary,
                helpText: l.t("打开额度仪表台", "Open Quota Telemetry"),
                size: 26
            ) {
                viewModel.jumpToSection(.quota)
            }

            Button {
                viewModel.refreshAll()
            } label: {
                RotatingRefreshIcon(isRefreshing: viewModel.isRefreshing)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.borderless)
            .help(l.t("刷新状态与额度", "Refresh"))

            Button(l.t("控制台", "Console")) {
                onOpenDashboard()
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    // MARK: - Clickable Provider Strip

    private var providerStrip: some View {
        HStack(spacing: 6) {
            ForEach(viewModel.providerStatuses.filter { $0.provider != .customCommand }) { st in
                let isHovered = hoveredProvider == st.provider
                Button {
                    viewModel.jumpToSection(.sessions, sessionProvider: st.provider)
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(st.installed ? st.provider.brandColor : Color.secondary.opacity(0.35))
                            .frame(width: 6, height: 6)
                        Text(st.provider.displayName)
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        if let lim = st.usageLimit, lim.isFuture {
                            Text(Self.hhmm(lim.resetAt))
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.orange)
                        } else if st.installed {
                            Text("\(st.sessionCount)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            Text(l.t("未装", "N/A"))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(isHovered
                                ? st.provider.brandColor.opacity(0.14)
                                : Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isHovered ? st.provider.brandColor.opacity(0.38) : Color.primary.opacity(0.06),
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    withAnimation(reduceMotion ? nil : DS.Motion.hover) {
                        hoveredProvider = hovering ? st.provider : (hoveredProvider == st.provider ? nil : hoveredProvider)
                    }
                }
                .help(l.t("点击查看 \(st.provider.displayName) 会话", "Inspect \(st.provider.displayName) sessions"))
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    // MARK: - Codex Mini Quota Strip (Remaining %)

    private func codexMiniQuotaCard(_ snap: ProviderQuotaSnapshot) -> some View {
        let rem5h = snap.effectivePrimaryRemainingPercent(at: viewModel.now) ?? 100
        let rem7d = snap.effectiveSecondaryRemainingPercent(at: viewModel.now)
        let resetDate = snap.effectivePrimaryResetDate(at: viewModel.now)
        let recDate = snap.recommendedResumeDate(at: viewModel.now)
        let isLowQuota = rem5h <= 15 || snap.activeLimit != nil
        let isStale = snap.isPrimaryStaleAfterReset(at: viewModel.now)

        return ElevatedCard(
            cornerRadius: DS.Radius.popoverCard,
            padding: 11,
            accentTint: isLowQuota ? .orange : nil,
            hoverLift: false
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: isLowQuota ? "hourglass.bottomhalf.filled" : "gauge.with.dots.needle.67percent")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DS.remainingQuotaColor(for: rem5h))
                    Text(l.t("Codex 5h 剩余额度", "Codex 5h Remaining"))
                        .font(.caption.weight(.semibold))
                    if let plan = snap.planType, !plan.isEmpty {
                        Text(plan.uppercased())
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(ProviderID.codex.brandColor.opacity(0.15), in: Capsule())
                            .foregroundStyle(ProviderID.codex.brandColor)
                    }
                    Spacer()
                    Button {
                        viewModel.jumpToSection(.quota)
                    } label: {
                        HStack(spacing: 2) {
                            Text(l.t("详情", "Details"))
                            Image(systemName: "chevron.right")
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(l.t("剩余 \(Int(round(rem5h)))%", "\(Int(round(rem5h)))% left"))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(DS.remainingQuotaColor(for: rem5h))
                            .contentTransition(.numericText())
                        if let resetDate {
                            Text(l.t("· \(Self.hhmm(resetDate)) 重置 (\(l.compactCountdown(resetDate, now: viewModel.now)))", "· resets \(Self.hhmm(resetDate)) (\(l.compactCountdown(resetDate, now: viewModel.now)))"))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else if isStale {
                            Text(l.t("· 已重置为可用", "· Reset available"))
                                .font(.caption2)
                                .foregroundStyle(.green)
                        }
                        Spacer()
                        if let rem7d {
                            Text(l.t("周剩 \(Int(round(rem7d)))%", "7d \(Int(round(rem7d)))%"))
                                .font(.caption2.monospacedDigit().weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    QuotaProgressBar(remainingPercent: rem5h, height: 6)
                }

                if isLowQuota, let recDate {
                    Button {
                        viewModel.openQuotaAutoResumeEditor(for: snap)
                    } label: {
                        Label(
                            l.t("\(Self.hhmm(recDate)) 一键预约自动「继续」", "Schedule \"Continue\" at \(Self.hhmm(recDate))"),
                            systemImage: "bell.badge.fill"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                }
            }
        }
    }

    private func usageLimitCard(_ limit: UsageLimitInfo) -> some View {
        let resetStr = Self.hhmm(limit.resetAt)
        let recStr = Self.hhmm(limit.recommendedResumeDate)
        return ElevatedCard(cornerRadius: DS.Radius.popoverCard, padding: 10, accentTint: .orange, hoverLift: false) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    PulsingStatusDot(color: .orange, isActive: true, size: 7)
                    Text(l.t("\(limit.provider.displayName) 额度受限", "\(limit.provider.displayName) Rate Limited"))
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text(l.t("重置 \(resetStr)", "Resets \(resetStr)"))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.orange)
                }
                Button {
                    viewModel.openQuickLimitResumeEditor(for: limit)
                } label: {
                    Label(l.t("\(recStr) 一键预约自动「继续」", "Schedule \"Continue\" at \(recStr)"), systemImage: "bell.badge.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Next Up Hero Task Card

    private func nextUpHeroCard(_ task: ScheduledTask) -> some View {
        let nextDate = task.nextFireDate(after: viewModel.now)
        let isRunning = viewModel.runningTaskIds.contains(task.id)
        let isConfirming = confirmingRunTaskId == task.id

        return ElevatedCard(
            cornerRadius: DS.Radius.popoverCard,
            padding: 12,
            accentTint: Color.accentColor,
            hoverLift: false
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    StatusPill(l.t("下一个触发", "NEXT UP"), color: .accentColor, icon: "bell.fill")
                    HStack(spacing: 3) {
                        ForEach(task.involvedProviders) { p in
                            Circle().fill(p.brandColor).frame(width: 7, height: 7)
                        }
                    }
                    Spacer()
                    if let nextDate {
                        Text(l.countdown(nextDate, now: viewModel.now))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                            .contentTransition(.numericText())
                    }
                }

                Text(task.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if let nextDate {
                        Label(l.friendlyDateTime(nextDate, now: viewModel.now), systemImage: "clock")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text("·").foregroundStyle(.tertiary)
                    Text(l.t("\(task.targets.count) 个目标", "\(task.targets.count) target(s)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()

                    if isRunning {
                        ProgressView().controlSize(.small).scaleEffect(0.75)
                    } else {
                        HStack(spacing: 3) {
                            HoverIconButton(
                                systemImage: "play.fill",
                                tint: .accentColor,
                                helpText: l.t("立即执行", "Run Now"),
                                size: 24
                            ) {
                                withAnimation(DS.Motion.snappy) {
                                    confirmingRunTaskId = isConfirming ? nil : task.id
                                }
                            }

                            if task.isOnce {
                                HoverMenuIconButton(
                                    systemImage: "zzz",
                                    tint: .secondary,
                                    helpText: l.t("一键延后", "Snooze"),
                                    size: 24
                                ) {
                                    Button(l.t("延后 15 分钟", "Snooze +15m")) { viewModel.snoozeTask(task, byMinutes: 15) }
                                    Button(l.t("延后 30 分钟", "Snooze +30m")) { viewModel.snoozeTask(task, byMinutes: 30) }
                                    Button(l.t("延后 1 小时", "Snooze +1h")) { viewModel.snoozeTask(task, byMinutes: 60) }
                                }
                            }

                            HoverIconButton(
                                systemImage: "pencil",
                                tint: .secondary,
                                helpText: l.t("编辑", "Edit"),
                                size: 24
                            ) {
                                viewModel.openEditTaskEditor(task)
                            }

                            HoverIconButton(
                                systemImage: "pause.circle",
                                tint: .secondary,
                                helpText: l.t("暂停", "Pause"),
                                size: 24
                            ) {
                                viewModel.toggleTask(task)
                            }
                        }
                    }
                }

                if isConfirming {
                    inlineRunConfirmBar(task)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                let names = task.targets.map(\.threadName).joined(separator: "、")
                Text(names)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Compact Task Row

    private func popoverTaskRow(_ task: ScheduledTask) -> some View {
        let isRunning = viewModel.runningTaskIds.contains(task.id)
        let isConfirming = confirmingRunTaskId == task.id

        return ElevatedCard(cornerRadius: DS.Radius.popoverCard, padding: 10, hoverLift: false) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    HStack(spacing: 3) {
                        ForEach(task.involvedProviders) { p in
                            Circle().fill(p.brandColor).frame(width: 6.5, height: 6.5)
                        }
                    }
                    Text(task.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    if let next = task.nextFireDate(after: viewModel.now) {
                        Text(l.compactCountdown(next, now: viewModel.now))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.blue)
                            .contentTransition(.numericText())
                    }
                }

                HStack(spacing: 6) {
                    Text(l.scheduleDisplay(task.schedule))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("·").foregroundStyle(.tertiary)
                    Text(l.t("\(task.targets.count) 目标", "\(task.targets.count) tgt"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if isRunning {
                        ProgressView().controlSize(.small).scaleEffect(0.72)
                    } else {
                        HoverIconButton(systemImage: "play.fill", tint: .accentColor, helpText: l.t("立即执行", "Run Now"), size: 22) {
                            withAnimation(DS.Motion.snappy) {
                                confirmingRunTaskId = isConfirming ? nil : task.id
                            }
                        }
                        if task.isOnce {
                            HoverMenuIconButton(systemImage: "zzz", tint: .secondary, helpText: l.t("延后", "Snooze"), size: 22) {
                                Button("+15m") { viewModel.snoozeTask(task, byMinutes: 15) }
                                Button("+30m") { viewModel.snoozeTask(task, byMinutes: 30) }
                                Button("+1h") { viewModel.snoozeTask(task, byMinutes: 60) }
                            }
                        }
                        HoverIconButton(systemImage: "pencil", tint: .secondary, helpText: l.t("编辑", "Edit"), size: 22) {
                            viewModel.openEditTaskEditor(task)
                        }
                        HoverIconButton(systemImage: "pause.circle", tint: .secondary, helpText: l.t("暂停", "Pause"), size: 22) {
                            viewModel.toggleTask(task)
                        }
                    }
                }

                if isConfirming {
                    inlineRunConfirmBar(task)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    private func inlineRunConfirmBar(_ task: ScheduledTask) -> some View {
        HStack(spacing: 8) {
            Text(l.t("立即发送到 \(task.targets.count) 个目标？", "Send to \(task.targets.count) target(s) now?"))
                .font(.caption2.weight(.medium))
                .foregroundStyle(.orange)
            Spacer()
            Button(l.t("取消", "Cancel")) {
                withAnimation(DS.Motion.snappy) { confirmingRunTaskId = nil }
            }
            .controlSize(.mini)
            Button(l.t("确认发送", "Send")) {
                withAnimation(DS.Motion.snappy) { confirmingRunTaskId = nil }
                viewModel.runTaskNow(task)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.mini)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var emptyTasksCard: some View {
        ElevatedCard(cornerRadius: DS.Radius.popoverCard, padding: 20, hoverLift: false) {
            VStack(spacing: 8) {
                Image(systemName: "bell.badge")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor.opacity(0.8))
                Text(l.t("暂无待执行任务", "No scheduled tasks"))
                    .font(.subheadline.weight(.medium))
                Text(l.t(
                    "由原生 macOS launchd 托管，关闭应用或锁屏均准点触发。",
                    "Runs via native macOS launchd — even while locked or closed."
                ))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                Button {
                    viewModel.openNewTaskEditor()
                } label: {
                    Label(l.t("新建定时任务", "New Task"), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack(spacing: 8) {
            Button {
                viewModel.openNewTaskEditor()
            } label: {
                Label(l.t("新建任务", "New Task"), systemImage: "plus")
            }
            .controlSize(.small)

            Button {
                NSWorkspace.shared.open(viewModel.paths.logsDirectory)
            } label: {
                Image(systemName: "folder")
            }
            .controlSize(.small)
            .help(l.t("打开日志目录", "Open Logs Folder"))

            Spacer()

            Button(l.t("退出", "Quit")) {
                onQuit()
            }
            .controlSize(.small)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private static func hhmm(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}
