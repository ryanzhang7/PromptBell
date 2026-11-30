import SwiftUI
import AppKit
import PromptBellCore

public struct MenuBarPopoverView: View {
    @ObservedObject var viewModel: AppViewModel
    let onOpenDashboard: () -> Void
    let onQuit: () -> Void

    private var l: L10n { viewModel.l10n }

    public var body: some View {
        VStack(spacing: 0) {
            headerSection
            providerStrip
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(viewModel.activeUsageLimits, id: \.provider) { limit in
                        usageLimitCard(limit)
                    }
                    activeTasksSection
                }
                .padding(14)
            }
            Divider()
            footerSection
        }
        .frame(width: 400, height: 520)
    }

    private var headerSection: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("PromptBell")
                        .font(.headline)
                    if viewModel.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                    }
                }
                HStack(spacing: 8) {
                    Label(
                        viewModel.sleepAssertionActive
                            ? l.t("防休眠生效中", "Sleep Prevented")
                            : l.t("防休眠待机", "Idle Sleep Normal"),
                        systemImage: viewModel.sleepAssertionActive ? "bolt.shield.fill" : "moon"
                    )
                    .font(.caption2)
                    .foregroundStyle(viewModel.sleepAssertionActive ? .blue : .secondary)

                    Text("·")
                        .foregroundStyle(.tertiary)

                    Text(l.t("活跃窗口 \(viewModel.loadedCodexSessions.count)", "\(viewModel.loadedCodexSessions.count) active"))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(l.t("打开控制台", "Console")) {
                onOpenDashboard()
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var providerStrip: some View {
        HStack(spacing: 6) {
            ForEach(viewModel.providerStatuses.filter { $0.provider != .customCommand }) { st in
                HStack(spacing: 4) {
                    Circle()
                        .fill(st.installed ? st.provider.brandColor : Color.secondary.opacity(0.35))
                        .frame(width: 6, height: 6)
                    Text(st.provider.displayName)
                        .font(.caption2.weight(.medium))
                    if let lim = st.usageLimit, lim.isFuture {
                        Text(Self.hhmm(lim.resetAt))
                            .font(.caption2.monospacedDigit())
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
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(Capsule())
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private func usageLimitCard(_ limit: UsageLimitInfo) -> some View {
        let resetStr = Self.hhmm(limit.resetAt)
        let recStr = Self.hhmm(limit.recommendedResumeDate)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "hourglass.bottomhalf.filled")
                    .foregroundStyle(.orange)
                Text(l.t("\(limit.provider.displayName) 额度限制", "\(limit.provider.displayName) Usage Limit"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(l.t("重置 \(resetStr)", "Resets \(resetStr)"))
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.15))
                    .foregroundStyle(.orange)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            Text(l.t(
                "将于 \(l.countdown(limit.resetAt, now: viewModel.now)) 恢复额度。可一键定时发送「继续」，并开启限额退避重试。",
                "Resets \(l.countdown(limit.resetAt, now: viewModel.now)). Schedule \"Continue\" with auto-backoff retry."
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            Button {
                viewModel.openQuickLimitResumeEditor(for: limit)
            } label: {
                Label(
                    l.t("\(recStr) 一键定时发送「继续」", "Schedule \"Continue\" at \(recStr)"),
                    systemImage: "bell.badge.fill"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
        }
        .padding(10)
        .background(Color.orange.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.orange.opacity(0.26), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var activeTasksSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(l.t("待执行任务 (\(viewModel.activeTasks.count))", "Upcoming (\(viewModel.activeTasks.count))"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            if viewModel.activeTasks.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "bell.slash")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text(l.t("暂无待执行任务", "No scheduled tasks"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(l.t(
                        "任务由 macOS launchd 调度，关闭本应用及锁屏均不影响准点触发。",
                        "Tasks run via native macOS launchd — even while locked or closed."
                    ))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                ForEach(viewModel.activeTasks) { task in
                    popoverTaskRow(task)
                }
            }
        }
    }

    private func popoverTaskRow(_ task: ScheduledTask) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                HStack(spacing: 3) {
                    ForEach(task.involvedProviders) { p in
                        Circle()
                            .fill(p.brandColor)
                            .frame(width: 7, height: 7)
                    }
                }
                Text(task.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
                if let next = task.nextFireDate(after: viewModel.now) {
                    Text(l.countdown(next, now: viewModel.now))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.blue)
                }
            }

            HStack(spacing: 6) {
                Text(l.scheduleDisplay(task.schedule))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text("·")
                    .foregroundStyle(.tertiary)
                Text(l.t("\(task.targets.count) 个目标", "\(task.targets.count) target(s)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if viewModel.runningTaskIds.contains(task.id) {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                } else {
                    Button { viewModel.runTaskNow(task) } label: { Image(systemName: "play.fill") }
                        .buttonStyle(.borderless)
                        .help(l.t("立即执行", "Run Now"))
                    Button { viewModel.openEditTaskEditor(task) } label: { Image(systemName: "pencil") }
                        .buttonStyle(.borderless)
                        .help(l.t("编辑", "Edit"))
                    Button { viewModel.toggleTask(task) } label: { Image(systemName: "pause.circle") }
                        .buttonStyle(.borderless)
                        .help(l.t("暂停", "Pause"))
                }
            }

            let names = task.targets.map(\.threadName).joined(separator: "、")
            Text(names)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }

    private var footerSection: some View {
        HStack(spacing: 8) {
            Button {
                viewModel.openNewTaskEditor()
            } label: {
                Label(l.t("新建任务", "New Task"), systemImage: "plus")
            }
            .controlSize(.small)

            Button {
                viewModel.refreshAll()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .controlSize(.small)
            .help(l.t("刷新状态", "Refresh"))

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
