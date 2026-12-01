import SwiftUI
import AppKit
import PromptBellCore

private enum ChartMetricMode: String, CaseIterable, Hashable {
    case turns
    case tokens
}

public struct QuotaDashboardView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @State private var chartProvider: ProviderID = .codex
    @State private var chartMetric: ChartMetricMode = .turns
    @State private var hoveredDayId: String? = nil
    @State private var barsAppeared: Bool = false

    private var l: L10n { viewModel.l10n }

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    /// 智能排序：有官方额度/限额置顶 → 有今日或近 5h 活跃数据紧随其后（按用量降序） → 无数据引擎自动沉底
    private var sortedProviders: [ProviderID] {
        let base: [ProviderID] = [.codex, .geminiCLI, .claudeCode]
        return base.sorted { lhs, rhs in
            let sL = snapshot(for: lhs)
            let sR = snapshot(for: rhs)
            let tierL = priorityTier(for: sL)
            let tierR = priorityTier(for: sR)
            if tierL != tierR { return tierL > tierR }
            let scoreL = activityScore(for: sL)
            let scoreR = activityScore(for: sR)
            if scoreL != scoreR { return scoreL > scoreR }
            return base.firstIndex(of: lhs)! < base.firstIndex(of: rhs)!
        }
    }

    private func snapshot(for provider: ProviderID) -> ProviderQuotaSnapshot? {
        viewModel.quotaSnapshots.first { $0.provider == provider }
    }

    private func priorityTier(for snap: ProviderQuotaSnapshot?) -> Int {
        guard let snap else { return 0 }
        let hasOfficialQuota = snap.effectivePrimaryRemainingPercent(at: viewModel.now) != nil
            || snap.effectiveSecondaryRemainingPercent(at: viewModel.now) != nil
            || snap.activeLimit != nil
        if hasOfficialQuota { return 3 }
        let hasActiveUsage = snap.todayTokens > 0 || snap.windowTokens > 0 || snap.todayTurns > 0 || snap.windowTurns > 0
        if hasActiveUsage { return 2 }
        let has7dHistory = snap.dailyBuckets.contains { $0.tokens > 0 || $0.turns > 0 }
        if has7dHistory { return 1 }
        return 0
    }

    private func activityScore(for snap: ProviderQuotaSnapshot?) -> Int {
        guard let snap else { return 0 }
        return snap.todayTokens + snap.windowTokens + snap.todayTurns * 1000
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.6)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(sortedProviders.enumerated()), id: \.element) { idx, provider in
                        providerFullWidthCard(for: provider)
                            .staggeredAppear(index: idx)
                    }

                    sevenDayTrendCard
                        .staggeredAppear(index: 3)

                    providerDiagnosticsCard
                        .staggeredAppear(index: 4)
                }
                .padding(22)
                .animation(reduceMotion ? nil : DS.Motion.smooth, value: sortedProviders)
            }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(l.t("额度与用量仪表台", "Quota & Usage Telemetry"))
                        .font(.title2.weight(.semibold))
                    StatusPill(
                        l.t("纯本地只读 · 零凭据访问", "Local Read-Only"),
                        color: .green,
                        icon: "lock.shield.fill"
                    )
                }
                Text(l.t(
                    "统一按「剩余可用 %」展示（100% 绿色满额 → 0% 红色耗尽），有额度/数据的引擎自动置顶排序",
                    "Displayed as Remaining % (100% green → 0% red); active providers with quota or data are automatically sorted first"
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                viewModel.refreshAll()
            } label: {
                HStack(spacing: 5) {
                    RotatingRefreshIcon(isRefreshing: viewModel.isRefreshing)
                    Text(l.t("刷新遥测", "Refresh"))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .buttonStyle(.bordered)
            .fixedSize()
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    // MARK: - Unified Full-Width Provider Cards

    @ViewBuilder
    private func providerFullWidthCard(for provider: ProviderID) -> some View {
        switch provider {
        case .codex:
            codexFullCard
        case .geminiCLI:
            localTelemetryFullCard(
                provider: .geminiCLI,
                snap: viewModel.geminiQuota,
                title: (viewModel.geminiQuota?.companionSourceName != nil) ? "Gemini / Antigravity" : "Gemini CLI",
                subtitle: (viewModel.geminiQuota?.companionSourceName != nil)
                    ? l.t("云端剩余 % 不落盘；已聚合 Antigravity 与 Gemini CLI 账单级用量", "Cloud % isn't local; aggregates Antigravity + Gemini CLI exact logs")
                    : l.t("基于本地聊天日志统计请求量与 Token", "Tracks local Gemini CLI chat turns & tokens"),
                emptyHint: l.t("今日暂无 Gemini / Antigravity 本地对话记录", "No Gemini / Antigravity turns recorded today")
            )
        case .claudeCode:
            localTelemetryFullCard(
                provider: .claudeCode,
                snap: viewModel.claudeQuota,
                title: "Claude Code",
                subtitle: l.t("官方剩余 % 不落盘；精准追踪本地 5h 窗口与 Token 构成", "Official % isn't local; tracks exact 5h window & token breakdown"),
                emptyHint: l.t("今日暂无 Claude Code 本地对话记录", "No Claude Code turns recorded today")
            )
        case .customCommand:
            EmptyView()
        }
    }

    // MARK: - Codex Full-Width Card

    private var codexFullCard: some View {
        let snap = viewModel.codexQuota
        let primaryRemaining = snap?.effectivePrimaryRemainingPercent(at: viewModel.now)
        let secondaryRemaining = snap?.effectiveSecondaryRemainingPercent(at: viewModel.now)
        let isStale = snap?.isPrimaryStaleAfterReset(at: viewModel.now) ?? false
        let resetDate = snap?.effectivePrimaryResetDate(at: viewModel.now)
        let recDate = snap?.recommendedResumeDate(at: viewModel.now)
        let isLowQuota = (primaryRemaining ?? 100) <= 15 || snap?.activeLimit != nil

        return ElevatedCard(
            cornerRadius: DS.Radius.card,
            padding: 18,
            accentTint: isLowQuota ? .orange : nil
        ) {
            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack(spacing: 10) {
                    providerIconBox(.codex)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("Codex")
                                .font(.headline)
                                .fixedSize()
                            if let plan = snap?.planType, !plan.isEmpty {
                                StatusPill(plan.uppercased(), color: ProviderID.codex.brandColor)
                            }
                            if let snap {
                                StatusPill(
                                    l.telemetrySourceLabel(snap.source),
                                    color: snap.source == .officialTelemetry ? .green : .orange,
                                    icon: snap.source == .officialTelemetry ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                                )
                            }
                            if let credits = snap?.creditsBalance, !credits.isEmpty {
                                StatusPill("Credits: \(credits)", color: .blue)
                            }
                        }
                        if let sampled = snap?.lastSampledAt {
                            Text(l.t("最近采样：\(l.relativePastTime(sampled, now: viewModel.now))", "Last sampled \(l.relativePastTime(sampled, now: viewModel.now))"))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Spacer(minLength: 12)

                    if let recDate {
                        Button {
                            if let snap { viewModel.openQuotaAutoResumeEditor(for: snap) }
                        } label: {
                            Label(
                                l.t("\(Self.hhmm(recDate)) 一键预约续跑", "Schedule at \(Self.hhmm(recDate))"),
                                systemImage: "bell.badge.fill"
                            )
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isLowQuota ? .orange : ProviderID.codex.brandColor)
                        .fixedSize()
                    } else {
                        Button {
                            viewModel.jumpToSection(.sessions, sessionProvider: .codex)
                        } label: {
                            Label(l.t("查看会话", "Sessions"), systemImage: "arrow.right.circle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                    }
                }

                Divider().opacity(0.55)

                // Body: 左侧固定 220 宽双环 + 右侧详情与 2×2 矩阵
                HStack(alignment: .center, spacing: 24) {
                    HStack(spacing: 18) {
                        if let rem5h = primaryRemaining {
                            QuotaRingGauge(
                                remainingPercent: rem5h,
                                title: l.t("5h 剩余", "5h Left"),
                                subtitle: isStale
                                    ? l.t("已重置", "Reset")
                                    : (resetDate.map { l.compactCountdown($0, now: viewModel.now) } ?? ""),
                                lineWidth: 10,
                                size: 108
                            )
                        } else {
                            placeholderGauge(title: l.t("5h 剩余", "5h Left"), size: 108)
                        }

                        if let rem7d = secondaryRemaining {
                            let sReset = snap?.secondaryWindow?.resetsAt
                            QuotaRingGauge(
                                remainingPercent: rem7d,
                                title: l.t("每周剩余", "7d Left"),
                                subtitle: sReset.map { Self.mmdd($0) } ?? "",
                                lineWidth: 8.5,
                                size: 94
                            )
                        } else {
                            placeholderGauge(title: l.t("每周剩余", "7d Left"), size: 94)
                        }
                    }
                    .frame(width: 220, alignment: .center)

                    VStack(alignment: .leading, spacing: 10) {
                        if let resetDate {
                            HStack(spacing: 8) {
                                PulsingStatusDot(
                                    color: isLowQuota ? .red : .green,
                                    isActive: isLowQuota,
                                    size: 7
                                )
                                Text(l.t(
                                    "5h 窗口将于 \(l.friendlyDateTime(resetDate, now: viewModel.now)) 重置（\(l.countdown(resetDate, now: viewModel.now))）",
                                    "5h window resets \(l.friendlyDateTime(resetDate, now: viewModel.now)) (\(l.countdown(resetDate, now: viewModel.now)))"
                                ))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .contentTransition(.numericText())
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        } else if isStale {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                Text(l.t("5h 窗口已重置为 100% 可用，将在下次对话后同步最新数值", "5h window reset passed (100% available) — syncs on next turn"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text(l.t("尚未在本地 Codex 日志中检测到额度采样，发一次对话即可自动同步。", "No Codex telemetry sampled yet — send a turn to sync automatically."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if let sWin = snap?.secondaryWindow, let rem7d = secondaryRemaining {
                            HStack(spacing: 8) {
                                Text(l.t("每周限额", "Weekly"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                                QuotaProgressBar(remainingPercent: rem7d, height: 6)
                                    .frame(maxWidth: 160)
                                let resetTxt = sWin.resetsAt.map { " · \(Self.mmddHHmm($0)) " + l.t("重置", "reset") } ?? ""
                                Text(l.t("剩余 \(Int(round(rem7d)))%（已用 \(Int(round(sWin.usedPercent)))%）\(resetTxt)", "\(Int(round(rem7d)))% left (\(Int(round(sWin.usedPercent)))% used)\(resetTxt)"))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                            spacing: 8
                        ) {
                            miniMetricBox(
                                label: l.t("近 5h 对话轮次", "5h Turns"),
                                value: "\(snap?.windowTurns ?? 0)",
                                tint: ProviderID.codex.brandColor
                            )
                            miniMetricBox(
                                label: l.t("今日对话轮次", "Today Turns"),
                                value: "\(snap?.todayTurns ?? 0)",
                                tint: .blue
                            )
                            miniMetricBox(
                                label: l.t("桌面活跃窗口", "Active Desktop"),
                                value: "\(viewModel.loadedCodexSessions.count)",
                                tint: .green
                            )
                            miniMetricBox(
                                label: l.t("主力模型", "Top Model"),
                                value: snap?.topModels.first ?? "—",
                                tint: .secondary
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: - Unified Full-Width Local Telemetry Card (Gemini/Antigravity & Claude Code)

    private func localTelemetryFullCard(
        provider: ProviderID,
        snap: ProviderQuotaSnapshot?,
        title: String,
        subtitle: String,
        emptyHint: String
    ) -> some View {
        let hasLimit = snap?.activeLimit != nil
        let b = snap?.todayBreakdown ?? .zero
        let hasData = (snap?.todayTokens ?? 0) > 0 || (snap?.windowTokens ?? 0) > 0 || (snap?.todayTurns ?? 0) > 0 || hasLimit
        let windowStart = snap?.localWindowStart
        let windowEnd = snap?.localWindowEndsAt
        let hasActive5hWindow: Bool = {
            guard let end = windowEnd else { return false }
            return end > viewModel.now && windowStart != nil
        }()

        // 5h 窗口剩余占比（刚开启接近 100%，临近滚出趋近 0%）
        let windowRemainingPct: Double = {
            guard windowStart != nil, let end = windowEnd, end > viewModel.now else { return 0 }
            let remaining = end.timeIntervalSince(viewModel.now)
            return min(100, max(0, (remaining / (5 * 3600)) * 100))
        }()

        // 今日缓存命中率（Cache Read / Total）
        let cacheHitPct: Double? = {
            guard b.totalTokens > 0, b.cacheReadTokens > 0 else { return nil }
            return min(100, max(0, (Double(b.cacheReadTokens) / Double(b.totalTokens)) * 100))
        }()

        let fourthMetricLabel: String
        let fourthMetricValue: String
        if let comp = snap?.companionSourceName, let agTurns = snap?.companionTodayTurns, agTurns > 0 {
            fourthMetricLabel = l.t("数据来源分布", "Active Source")
            fourthMetricValue = "\(comp) \(agTurns) " + l.t("轮", "turns")
        } else if let topModel = snap?.topModels.first, !topModel.isEmpty {
            fourthMetricLabel = l.t("主力模型", "Top Model")
            fourthMetricValue = topModel
        } else {
            let sessCount = viewModel.providerStatuses.first { $0.provider == provider }?.sessionCount ?? 0
            fourthMetricLabel = l.t("本地历史会话", "Local Sessions")
            fourthMetricValue = "\(sessCount)"
        }

        return ElevatedCard(
            cornerRadius: DS.Radius.card,
            padding: 18,
            accentTint: hasLimit ? .orange : nil
        ) {
            VStack(alignment: .leading, spacing: 14) {
                // Header（与 Codex 全宽大卡完全同构）
                HStack(spacing: 10) {
                    providerIconBox(provider)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(title)
                                .font(.headline)
                                .fixedSize()
                            if let comp = snap?.companionSourceName {
                                StatusPill("\(comp) + CLI", color: provider.brandColor)
                            }
                            StatusPill(
                                hasLimit
                                    ? l.t("限额冷却", "Rate Limited")
                                    : (hasData ? l.t("本地账单统计", "Local Usage") : l.t("暂无今日数据", "Idle Today")),
                                color: hasLimit ? .orange : (hasData ? provider.brandColor : .secondary),
                                icon: hasLimit ? "exclamationmark.triangle.fill" : (hasData ? "chart.bar.fill" : "moon.zzz")
                            )
                        }
                        HStack(spacing: 6) {
                            Text(subtitle)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                            if let sampled = snap?.lastSampledAt {
                                Text("·")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                Text(l.t("最近活跃 \(l.relativePastTime(sampled, now: viewModel.now))", "Active \(l.relativePastTime(sampled, now: viewModel.now))"))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .fixedSize()
                            }
                        }
                    }

                    Spacer(minLength: 12)

                    if let limit = snap?.activeLimit {
                        Button {
                            viewModel.openQuickLimitResumeEditor(for: limit)
                        } label: {
                            Label(
                                l.t("\(Self.hhmm(limit.recommendedResumeDate)) 一键预约续跑", "Schedule at \(Self.hhmm(limit.recommendedResumeDate))"),
                                systemImage: "bell.badge.fill"
                            )
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .fixedSize()
                    } else {
                        HStack(spacing: 8) {
                            Button {
                                viewModel.jumpToSection(.sessions, sessionProvider: provider)
                            } label: {
                                Label(l.t("查看会话", "Sessions"), systemImage: "arrow.right.circle")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()

                            Button {
                                viewModel.openNewTaskEditor(startWithNewBlankTaskProvider: provider)
                            } label: {
                                Label(l.t("新建定时", "New Task"), systemImage: "plus")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                        }
                    }
                }

                Divider().opacity(0.55)

                // Body: 左侧固定 220 宽双环（与 Codex 垂直齐平） + 右侧详情与 2×2 指标格
                HStack(alignment: .center, spacing: 24) {
                    HStack(spacing: 18) {
                        if let limit = snap?.activeLimit {
                            QuotaRingGauge(
                                remainingPercent: 0,
                                title: l.t("5h 剩余", "5h Left"),
                                subtitle: l.compactCountdown(limit.resetAt, now: viewModel.now),
                                lineWidth: 10,
                                size: 108
                            )
                        } else if hasActive5hWindow, let end = windowEnd {
                            QuotaRingGauge(
                                remainingPercent: windowRemainingPct,
                                title: l.t("5h 活跃窗", "5h Window"),
                                subtitle: l.t("\(Self.hhmm(end)) 滚出", "~\(Self.hhmm(end))"),
                                centerText: l.compactCountdown(end, now: viewModel.now),
                                lineWidth: 10,
                                size: 108,
                                tint: provider.brandColor,
                                showDepletedAlertRing: false
                            )
                        } else {
                            placeholderGauge(title: l.t("5h 窗口", "5h Window"), size: 108)
                        }

                        if let hitPct = cacheHitPct {
                            QuotaRingGauge(
                                remainingPercent: hitPct,
                                title: l.t("缓存命中", "Cache Hit"),
                                subtitle: DS.formatCompactTokens(b.cacheReadTokens),
                                lineWidth: 8.5,
                                size: 94,
                                tint: Color(red: 0.14, green: 0.74, blue: 0.48),
                                showDepletedAlertRing: false
                            )
                        } else if hasData {
                            QuotaRingGauge(
                                remainingPercent: 100,
                                title: l.t("今日轮次", "Turns"),
                                subtitle: l.t("本地统计", "Local"),
                                centerText: "\(snap?.todayTurns ?? 0)",
                                lineWidth: 8.5,
                                size: 94,
                                tint: provider.brandColor,
                                showDepletedAlertRing: false
                            )
                        } else {
                            placeholderGauge(title: l.t("今日统计", "Today"), size: 94)
                        }
                    }
                    .frame(width: 220, alignment: .center)

                    VStack(alignment: .leading, spacing: 10) {
                        if let limit = snap?.activeLimit {
                            HStack(spacing: 8) {
                                PulsingStatusDot(color: .orange, isActive: true, size: 7)
                                Text(l.t(
                                    "已触发限额保护，预计 \(l.friendlyDateTime(limit.resetAt, now: viewModel.now)) 恢复（\(l.countdown(limit.resetAt, now: viewModel.now))）",
                                    "Rate limited — expected reset \(l.friendlyDateTime(limit.resetAt, now: viewModel.now)) (\(l.countdown(limit.resetAt, now: viewModel.now)))"
                                ))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.orange)
                            }
                        } else if hasActive5hWindow, let end = windowEnd {
                            HStack(spacing: 8) {
                                PulsingStatusDot(color: provider.brandColor, isActive: true, size: 7)
                                Text(l.t(
                                    "当前 5h 滚动窗口活跃中 · 预计 \(l.friendlyDateTime(end, now: viewModel.now)) 滚出（\(l.countdown(end, now: viewModel.now))）",
                                    "5h rolling window active · rolls over \(l.friendlyDateTime(end, now: viewModel.now)) (\(l.countdown(end, now: viewModel.now)))"
                                ))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .contentTransition(.numericText())
                            }
                        } else {
                            HStack(spacing: 6) {
                                Image(systemName: "moon.zzz")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(emptyHint)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        // Token 构成彩色堆叠条（全宽下特别舒展）
                        if b.totalTokens > 0 {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 10) {
                                    Text(l.t("今日 Token 构成", "Today Breakdown"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize()
                                    tokenBreakdownBar(b)
                                        .frame(maxWidth: 260)
                                    HStack(spacing: 8) {
                                        legendItem("In", count: b.inputTokens, color: .blue)
                                        legendItem("Out", count: b.outputTokens, color: .purple)
                                        if b.cacheReadTokens > 0 {
                                            legendItem("CacheR", count: b.cacheReadTokens, color: .green)
                                        }
                                        if b.cacheWriteTokens > 0 {
                                            legendItem("CacheW", count: b.cacheWriteTokens, color: .orange)
                                        }
                                    }
                                }
                            }
                        }

                        // 2×2 宽敞指标网格（与 Codex 卡片对齐）
                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                            spacing: 8
                        ) {
                            miniMetricBox(
                                label: l.t("近 5h 用量", "5h Tokens"),
                                value: DS.formatCompactTokens(snap?.windowTokens ?? 0),
                                tint: hasData ? provider.brandColor : .secondary
                            )
                            miniMetricBox(
                                label: l.t("今日总用量", "Today Tokens"),
                                value: DS.formatCompactTokens(snap?.todayTokens ?? 0),
                                tint: hasData ? .blue : .secondary
                            )
                            miniMetricBox(
                                label: l.t("今日对话轮次", "Today Turns"),
                                value: "\(snap?.todayTurns ?? 0)",
                                tint: hasData ? .green : .secondary
                            )
                            miniMetricBox(
                                label: fourthMetricLabel,
                                value: fourthMetricValue,
                                tint: .secondary
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: - 7-Day Interactive Animated Bar Chart

    private var sevenDayTrendCard: some View {
        let activeSnap = viewModel.quotaSnapshots.first { $0.provider == chartProvider }
        let buckets = activeSnap?.dailyBuckets ?? []
        let values = buckets.map { chartMetric == .turns ? $0.turns : $0.tokens }
        let maxVal = max(values.max() ?? 1, 1)
        let totalVal = values.reduce(0, +)

        return ElevatedCard(cornerRadius: DS.Radius.card, padding: 18, hoverLift: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l.t("近 7 日活跃趋势", "7-Day Activity Trend"))
                            .font(.headline)
                        Text(
                            chartMetric == .turns
                                ? l.t("近 7 天合计 \(totalVal) 轮对话（悬停柱体查看明细）", "\(totalVal) turns in last 7 days")
                                : l.t("近 7 天合计 \(DS.formatCompactTokens(totalVal)) Tokens", "\(DS.formatCompactTokens(totalVal)) tokens in last 7 days")
                        )
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    SlidingSegmentedControl(
                        options: [ProviderID.codex, .geminiCLI, .claudeCode],
                        selection: $chartProvider
                    ) { p in
                        switch p {
                        case .codex: return "Codex"
                        case .claudeCode: return "Claude"
                        case .geminiCLI: return "Gemini"
                        case .customCommand: return "CLI"
                        }
                    }

                    SlidingSegmentedControl(
                        options: [ChartMetricMode.turns, .tokens],
                        selection: $chartMetric
                    ) { m in
                        m == .turns ? l.t("轮次", "Turns") : "Tokens"
                    }
                }

                HStack(alignment: .bottom, spacing: 14) {
                    ForEach(Array(buckets.enumerated()), id: \.element.id) { idx, bucket in
                        let val = chartMetric == .turns ? bucket.turns : bucket.tokens
                        let ratio = Double(val) / Double(maxVal)
                        let isHovered = hoveredDayId == bucket.id
                        let isToday = Calendar.current.isDateInToday(bucket.date)
                        let barHeight: CGFloat = barsAppeared ? max(val > 0 ? 10 : 4, CGFloat(ratio) * 114) : 4

                        VStack(spacing: 6) {
                            Text(val > 0 ? (chartMetric == .turns ? "\(val)" : DS.formatCompactTokens(val)) : "0")
                                .font(.caption2.monospacedDigit().weight(isHovered ? .bold : .regular))
                                .foregroundStyle(isHovered ? chartProvider.brandColor : .secondary)
                                .opacity(isHovered || val > 0 ? 1 : 0.35)
                                .scaleEffect(isHovered ? 1.08 : 1.0)
                                .animation(DS.Motion.snappy, value: isHovered)

                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            chartProvider.brandColor.opacity(val > 0 ? (isHovered ? 0.95 : 0.72) : 0.12),
                                            chartProvider.brandColor.opacity(val > 0 ? (isHovered ? 1.0 : 0.92) : 0.16)
                                        ],
                                        startPoint: .bottom,
                                        endPoint: .top
                                    )
                                )
                                .frame(height: barHeight)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color.white.opacity(isHovered ? 0.32 : 0), lineWidth: 1)
                                )
                                .scaleEffect(x: isHovered ? 1.05 : 1.0, y: 1.0, anchor: .bottom)
                                .animation(
                                    reduceMotion ? nil : DS.Motion.barGrow.delay(barsAppeared ? 0 : Double(idx) * 0.045),
                                    value: barHeight
                                )
                                .animation(DS.Motion.snappy, value: isHovered)

                            Text(isToday ? l.t("今天", "Today") : Self.shortWeekdayOrDate(bucket.date, isChinese: l.isChinese))
                                .font(.caption2.weight(isToday || isHovered ? .semibold : .regular))
                                .foregroundStyle(isToday ? chartProvider.brandColor : (isHovered ? .primary : .secondary))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isHovered ? Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04) : Color.clear)
                        )
                        .onHover { hovering in
                            withAnimation(DS.Motion.hover) {
                                hoveredDayId = hovering ? bucket.id : (hoveredDayId == bucket.id ? nil : hoveredDayId)
                            }
                        }
                    }
                }
                .frame(height: 160)
                .padding(.top, 4)
                .onAppear {
                    if !barsAppeared {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            barsAppeared = true
                        }
                    }
                }
            }
        }
    }

    // MARK: - Provider Diagnostics Card

    private var providerDiagnosticsCard: some View {
        ElevatedCard(cornerRadius: DS.Radius.card, padding: 16, hoverLift: false) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(l.t("本机 AI 引擎诊断", "Local Provider Diagnostics"))
                        .font(.headline)
                    Spacer()
                    if let agCount = viewModel.geminiQuota?.companionConversationCount, agCount > 0 {
                        StatusPill("Antigravity · \(agCount) " + l.t("对话", "chats"), color: ProviderID.geminiCLI.brandColor)
                    }
                }

                VStack(spacing: 8) {
                    ForEach(viewModel.providerStatuses.filter { $0.provider != .customCommand }) { st in
                        HStack(spacing: 12) {
                            PulsingStatusDot(
                                color: st.installed ? (st.desktopRunning ? .green : st.provider.brandColor) : .secondary.opacity(0.4),
                                isActive: st.desktopRunning,
                                size: 7
                            )
                            Text(st.provider.displayName)
                                .font(.subheadline.weight(.medium))
                                .frame(width: 96, alignment: .leading)

                            if let ver = st.version {
                                StatusPill(ver, color: .secondary)
                            } else {
                                StatusPill(l.t("未安装", "Not Installed"), color: .secondary)
                            }

                            if let path = st.binaryPath {
                                Text(path)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Spacer()

                            if let path = st.binaryPath {
                                HoverIconButton(
                                    systemImage: "doc.on.doc",
                                    tint: .secondary,
                                    helpText: l.t("复制路径", "Copy Path"),
                                    size: 24
                                ) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(path, forType: .string)
                                    viewModel.showBanner(l.t("已复制 CLI 路径", "Copied binary path"))
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.03), in: RoundedRectangle(cornerRadius: DS.Radius.inner, style: .continuous))
                    }
                }
            }
        }
    }

    // MARK: - Subcomponents

    private func providerIconBox(_ provider: ProviderID) -> some View {
        Image(systemName: provider.symbolName)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(provider.brandColor)
            .frame(width: 30, height: 30)
            .background(provider.brandColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func placeholderGauge(title: String, size: CGFloat = 108) -> some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.08), style: StrokeStyle(lineWidth: 8, dash: [5, 5]))
            VStack(spacing: 2) {
                Text("—")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.tertiary)
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
    }

    private func miniMetricBox(label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint == .secondary ? .primary : tint)
                .contentTransition(.numericText())
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035), in: RoundedRectangle(cornerRadius: DS.Radius.inner, style: .continuous))
    }

    private func tokenBreakdownBar(_ b: TokenBreakdown) -> some View {
        let total = max(Double(b.totalTokens), 1)
        let parts: [(Double, Color)] = [
            (Double(b.inputTokens) / total, .blue),
            (Double(b.outputTokens) / total, .purple),
            (Double(b.cacheReadTokens) / total, .green),
            (Double(b.cacheWriteTokens) / total, .orange)
        ]
        return GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    if part.0 > 0.005 {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(part.1.opacity(0.85))
                            .frame(width: max(4, geo.size.width * part.0 - 2))
                    }
                }
            }
        }
        .frame(height: 7)
    }

    private func legendItem(_ title: String, count: Int, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text("\(title) \(DS.formatCompactTokens(count))")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private static func hhmm(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: date)
    }

    private static func mmdd(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "MM/dd"; return f.string(from: date)
    }

    private static func mmddHHmm(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"; return f.string(from: date)
    }

    private static func shortWeekdayOrDate(_ date: Date, isChinese: Bool) -> String {
        let f = DateFormatter()
        f.dateFormat = isChinese ? "M/d" : "MMM d"
        return f.string(from: date)
    }
}
