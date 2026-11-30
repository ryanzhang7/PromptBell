import SwiftUI
import AppKit
import CodexSchedulerCore

public struct MenuBarPopoverView: View {
    @ObservedObject var viewModel: AppViewModel
    let onOpenDashboard: () -> Void
    let onQuit: () -> Void

    public var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let limit = viewModel.usageLimit, limit.isFuture {
                        usageLimitCard(limit)
                    }
                    activeTasksSection
                }
                .padding(14)
            }
            Divider()
            footerSection
        }
        .frame(width: 380, height: 480)
    }

    private var headerSection: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("CodexScheduler")
                        .font(.headline)
                    if viewModel.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                    }
                }
                HStack(spacing: 8) {
                    Label(
                        viewModel.isDesktopRunning ? "桌面端运行中" : "桌面端未运行",
                        systemImage: "circle.fill"
                    )
                    .font(.caption2)
                    .foregroundStyle(viewModel.isDesktopRunning ? .green : .orange)

                    Label(
                        viewModel.sleepAssertionActive ? "防休眠生效中" : "防休眠待机",
                        systemImage: viewModel.sleepAssertionActive ? "bolt.shield.fill" : "moon"
                    )
                    .font(.caption2)
                    .foregroundStyle(viewModel.sleepAssertionActive ? .blue : .secondary)
                }
            }
            Spacer()
            Button("控制台") {
                onOpenDashboard()
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func usageLimitCard(_ limit: UsageLimitInfo) -> some View {
        let resetStr = Self.timeString(limit.resetAt)
        let recStr = Self.timeString(limit.recommendedResumeDate)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "hourglass.bottomhalf.filled")
                    .foregroundStyle(.orange)
                Text("检测到 Codex 额度限制")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("重置 \(resetStr)")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.15))
                    .foregroundStyle(.orange)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            Text("系统将在 \(viewModel.countdownText(to: limit.resetAt)) 恢复额度。可一键为当前已加载窗口预设「继续」。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button {
                viewModel.openQuickLimitResumeEditor()
            } label: {
                Label("\(recStr) 一键定时发送「继续」", systemImage: "sparkles")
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
                .stroke(Color.orange.opacity(0.25), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var activeTasksSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("待执行任务 (\(viewModel.activeTasks.count))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("活跃窗口 \(viewModel.loadedThreads.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if viewModel.activeTasks.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "calendar.badge.plus")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("暂无待执行任务")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("设定的定时任务由 macOS launchd 调度，关闭应用仍准点触发。")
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
            HStack(alignment: .firstTextBaseline) {
                Text(task.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
                if let next = task.nextFireDate(after: viewModel.now) {
                    Text(viewModel.countdownText(to: next))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.blue)
                }
            }

            HStack(spacing: 6) {
                Text(task.schedule.displayText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text("·")
                    .foregroundStyle(.tertiary)
                Text("\(task.targets.count) 个窗口")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if viewModel.runningTaskIds.contains(task.id) {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                } else {
                    Button {
                        viewModel.runTaskNow(task)
                    } label: {
                        Image(systemName: "play.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("立即执行")

                    Button {
                        viewModel.openEditTaskEditor(task)
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .help("编辑任务")

                    Button {
                        viewModel.toggleTask(task)
                    } label: {
                        Image(systemName: "pause.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("暂停任务")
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
                Label("新建任务", systemImage: "plus")
            }
            .controlSize(.small)

            Button {
                viewModel.refreshAll()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .controlSize(.small)
            .help("刷新状态")

            Button {
                NSWorkspace.shared.open(viewModel.paths.logsDirectory)
            } label: {
                Image(systemName: "folder")
            }
            .controlSize(.small)
            .help("打开日志目录")

            Spacer()

            Button("退出") {
                onQuit()
            }
            .controlSize(.small)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private static func timeString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}
