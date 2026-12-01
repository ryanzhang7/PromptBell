import SwiftUI
import AppKit
import PromptBellCore

// MARK: - Design Tokens & Motion Language

public enum DS {
    public enum Radius {
        public static let card: CGFloat = 14
        public static let popoverCard: CGFloat = 11
        public static let inner: CGFloat = 8
        public static let badge: CGFloat = 6
    }

    public enum Motion {
        public static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.82)
        public static let smooth = Animation.spring(response: 0.38, dampingFraction: 0.86)
        public static let gauge = Animation.spring(response: 0.68, dampingFraction: 0.84)
        public static let hover = Animation.easeOut(duration: 0.16)
        public static let barGrow = Animation.spring(response: 0.52, dampingFraction: 0.82)
    }

    /// 按「剩余可用百分比」映射语义色彩（与官方心智一致：100% 满额 = 翡翠绿，0% 耗尽 = 警示红）
    public static func remainingQuotaColor(for remainingPercent: Double) -> Color {
        if remainingPercent >= 50 {
            return Color(red: 0.14, green: 0.74, blue: 0.48)
        } else if remainingPercent >= 25 {
            return Color(red: 0.22, green: 0.62, blue: 0.96)
        } else if remainingPercent >= 10 {
            return Color(red: 0.95, green: 0.58, blue: 0.14)
        } else {
            return Color(red: 0.92, green: 0.29, blue: 0.27)
        }
    }

    public static func formatCompactTokens(_ count: Int) -> String {
        if count >= 1_000_000_000 {
            return String(format: "%.1fB", Double(count) / 1_000_000_000.0)
        }
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fk", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}

// MARK: - Elevated Interactive Card

public struct ElevatedCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    let cornerRadius: CGFloat
    let padding: CGFloat
    let accentTint: Color?
    let hoverLift: Bool
    let content: Content

    public init(
        cornerRadius: CGFloat = DS.Radius.card,
        padding: CGFloat = 16,
        accentTint: Color? = nil,
        hoverLift: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.accentTint = accentTint
        self.hoverLift = hoverLift
        self.content = content()
    }

    private var fillStyle: some ShapeStyle {
        if let tint = accentTint {
            return AnyShapeStyle(tint.opacity(colorScheme == .dark ? 0.12 : 0.07))
        }
        return AnyShapeStyle(
            colorScheme == .dark
                ? Color(nsColor: .controlBackgroundColor).opacity(isHovered ? 0.96 : 0.85)
                : Color(nsColor: .controlBackgroundColor)
        )
    }

    private var borderColor: Color {
        if let tint = accentTint {
            return tint.opacity(isHovered ? 0.42 : 0.26)
        }
        if colorScheme == .dark {
            return Color.white.opacity(isHovered ? 0.18 : 0.09)
        }
        return Color.black.opacity(isHovered ? 0.14 : 0.07)
    }

    public var body: some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fillStyle)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .shadow(
                color: Color.black.opacity(
                    colorScheme == .dark
                        ? (isHovered ? 0.34 : 0.22)
                        : (isHovered ? 0.09 : 0.045)
                ),
                radius: isHovered ? 12 : 6,
                x: 0,
                y: isHovered ? 5 : 2
            )
            .offset(y: (hoverLift && isHovered && !reduceMotion) ? -1.5 : 0)
            .animation(DS.Motion.hover, value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

// MARK: - Staggered Entrance Modifier

public struct StaggeredAppearModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let index: Int
    @State private var appeared = false

    public func body(content: Content) -> some View {
        content
            .opacity(appeared || reduceMotion ? 1 : 0)
            .offset(y: (appeared || reduceMotion) ? 0 : 8)
            .onAppear {
                guard !appeared else { return }
                let delay = min(Double(index) * 0.04, 0.28)
                withAnimation(DS.Motion.smooth.delay(delay)) {
                    appeared = true
                }
            }
    }
}

public extension View {
    func staggeredAppear(index: Int) -> some View {
        modifier(StaggeredAppearModifier(index: index))
    }
}

// MARK: - Tactile Button Styles, Hover Icon Button & Clean Menu Icon Button

public struct PressScaleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.965 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(DS.Motion.snappy, value: configuration.isPressed)
    }
}

public struct HoverIconButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    let systemImage: String
    let tint: Color
    let helpText: String
    let size: CGFloat
    let action: () -> Void

    public init(
        systemImage: String,
        tint: Color = .secondary,
        helpText: String = "",
        size: CGFloat = 28,
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.tint = tint
        self.helpText = helpText
        self.size = size
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(isHovered ? tint : tint.opacity(0.84))
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isHovered ? tint.opacity(0.15) : Color.clear)
                )
        }
        .buttonStyle(PressScaleButtonStyle())
        .help(helpText)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : DS.Motion.hover) {
                isHovered = hovering
            }
        }
    }
}

/// 隐藏原生丑陋下拉三角的干净菜单图标按钮（与 HoverIconButton 视觉完全统一）
public struct HoverMenuIconButton<MenuContent: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    let systemImage: String
    let tint: Color
    let helpText: String
    let size: CGFloat
    let menuContent: MenuContent

    public init(
        systemImage: String,
        tint: Color = .secondary,
        helpText: String = "",
        size: CGFloat = 28,
        @ViewBuilder content: () -> MenuContent
    ) {
        self.systemImage = systemImage
        self.tint = tint
        self.helpText = helpText
        self.size = size
        self.menuContent = content()
    }

    public var body: some View {
        Menu {
            menuContent
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(isHovered ? tint : tint.opacity(0.84))
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isHovered ? tint.opacity(0.15) : Color.clear)
                )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: size, height: size)
        .help(helpText)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : DS.Motion.hover) {
                isHovered = hovering
            }
        }
    }
}

// MARK: - Pulsing Status Dot & Rotating Refresh Icon

public struct PulsingStatusDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let color: Color
    let isActive: Bool
    let size: CGFloat

    public init(color: Color, isActive: Bool = true, size: CGFloat = 7) {
        self.color = color
        self.isActive = isActive
        self.size = size
    }

    public var body: some View {
        ZStack {
            // 柔和双层光晕（不启用 120Hz repeatForever 动画，确保常驻菜单栏零 CPU 空转）
            if isActive {
                Circle()
                    .fill(color.opacity(0.24))
                    .frame(width: size * 1.95, height: size * 1.95)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size * 2.0, height: size * 2.0)
        .scaleEffect(isActive ? 1.0 : 0.92)
        .animation(reduceMotion ? nil : DS.Motion.snappy, value: isActive)
    }
}

public struct RotatingRefreshIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isRefreshing: Bool

    public init(isRefreshing: Bool) {
        self.isRefreshing = isRefreshing
    }

    public var body: some View {
        if isRefreshing && !reduceMotion {
            SpinningRefreshGlyph()
                .id("refresh-spinning")
        } else {
            Image(systemName: "arrow.clockwise")
                .id("refresh-idle")
        }
    }
}

private struct SpinningRefreshGlyph: View {
    @State private var spinning = false

    var body: some View {
        Image(systemName: "arrow.clockwise")
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spinning)
            .onAppear { spinning = true }
    }
}

// MARK: - Status Pill & Non-Wrapping Sliding Segmented Control

public struct StatusPill: View {
    let text: String
    let color: Color
    let icon: String?

    public init(_ text: String, color: Color, icon: String? = nil) {
        self.text = text
        self.color = color
        self.icon = icon
    }

    public var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
            }
            Text(text)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(color.opacity(0.15))
        .foregroundStyle(color)
        .clipShape(Capsule())
        .fixedSize(horizontal: true, vertical: false)
    }
}

public struct SlidingSegmentedControl<Option: Hashable>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var highlightNS

    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    let badgeCount: ((Option) -> Int?)?

    public init(
        options: [Option],
        selection: Binding<Option>,
        badgeCount: ((Option) -> Int?)? = nil,
        label: @escaping (Option) -> String
    ) {
        self.options = options
        self._selection = selection
        self.badgeCount = badgeCount
        self.label = label
    }

    public var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selection
                Button {
                    withAnimation(reduceMotion ? nil : DS.Motion.snappy) {
                        selection = option
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(label(option))
                            .font(.caption.weight(isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        if let count = badgeCount?(option), count > 0 {
                            Text("\(count)")
                                .font(.caption2.monospacedDigit())
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule()
                                        .fill(Color.primary.opacity(isSelected ? 0.12 : 0.06))
                                )
                        }
                    }
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
                                .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.08), radius: 3, x: 0, y: 1)
                                .matchedGeometryEffect(id: "segment-pill", in: highlightNS)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            Capsule()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.055))
        )
        .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - Remaining Quota Ring Gauge & Progress Bar

public struct QuotaRingGauge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animatedProgress: Double = 0

    let remainingPercent: Double
    let title: String
    let subtitle: String
    let centerText: String?
    let lineWidth: CGFloat
    let size: CGFloat
    let tint: Color
    let showDepletedAlertRing: Bool

    public init(
        remainingPercent: Double,
        title: String,
        subtitle: String,
        centerText: String? = nil,
        lineWidth: CGFloat = 9,
        size: CGFloat = 104,
        tint: Color? = nil,
        showDepletedAlertRing: Bool = true
    ) {
        self.remainingPercent = min(100, max(0, remainingPercent))
        self.title = title
        self.subtitle = subtitle
        self.centerText = centerText
        self.lineWidth = lineWidth
        self.size = size
        self.tint = tint ?? DS.remainingQuotaColor(for: self.remainingPercent)
        self.showDepletedAlertRing = showDepletedAlertRing
    }

    private var isDepleted: Bool { showDepletedAlertRing && remainingPercent < 1.0 }

    public var body: some View {
        ZStack {
            Circle()
                .stroke(
                    isDepleted ? tint.opacity(0.28) : Color.primary.opacity(0.09),
                    lineWidth: lineWidth
                )

            if animatedProgress > 0.004 {
                Circle()
                    .trim(from: 0, to: animatedProgress)
                    .stroke(
                        AngularGradient(
                            gradient: Gradient(colors: [tint.opacity(0.76), tint]),
                            center: .center,
                            startAngle: .degrees(0),
                            endAngle: .degrees(360)
                        ),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
            }

            VStack(spacing: 1) {
                Text(centerText ?? "\(Int(round(remainingPercent)))%")
                    .font(.system(size: centerText == nil ? size * 0.22 : size * 0.18, weight: .bold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                    .foregroundStyle(isDepleted ? tint : .primary)
                    .lineLimit(1)
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 9.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
        }
        .frame(width: size, height: size)
        .onAppear {
            withAnimation(reduceMotion ? nil : DS.Motion.gauge) {
                animatedProgress = remainingPercent / 100.0
            }
        }
        .onChange(of: remainingPercent) { _, newValue in
            withAnimation(reduceMotion ? nil : DS.Motion.gauge) {
                animatedProgress = min(100, max(0, newValue)) / 100.0
            }
        }
    }
}

public struct QuotaProgressBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animatedFraction: Double = 0

    let percent: Double
    let height: CGFloat
    let tint: Color
    let emptyTrackTint: Color?

    /// 用于剩余额度条时传 remainingPercent，默认使用 DS.remainingQuotaColor
    public init(
        remainingPercent: Double,
        height: CGFloat = 6,
        tint: Color? = nil
    ) {
        let clamped = min(100, max(0, remainingPercent))
        let col = tint ?? DS.remainingQuotaColor(for: clamped)
        self.percent = clamped
        self.height = height
        self.tint = col
        self.emptyTrackTint = clamped < 1.0 ? col.opacity(0.24) : nil
    }

    /// 用于正向时间/进度条（例如 5h 滚动窗口流逝进度）
    public init(
        progressPercent: Double,
        height: CGFloat = 6,
        tint: Color
    ) {
        self.percent = min(100, max(0, progressPercent))
        self.height = height
        self.tint = tint
        self.emptyTrackTint = nil
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(emptyTrackTint ?? Color.primary.opacity(0.09))
                if animatedFraction > 0.005 {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.78), tint],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(height, geo.size.width * animatedFraction))
                }
            }
        }
        .frame(height: height)
        .onAppear {
            withAnimation(reduceMotion ? nil : DS.Motion.gauge) {
                animatedFraction = percent / 100.0
            }
        }
        .onChange(of: percent) { _, newValue in
            withAnimation(reduceMotion ? nil : DS.Motion.gauge) {
                animatedFraction = min(100, max(0, newValue)) / 100.0
            }
        }
    }
}

// MARK: - Floating Toast & Empty State

public struct FloatingToastView: View {
    let message: String
    let isError: Bool
    let onDismiss: () -> Void

    public init(message: String, isError: Bool, onDismiss: @escaping () -> Void) {
        self.message = message
        self.isError = isError
        self.onDismiss = onDismiss
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(isError ? .red : .green)
            Text(message)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder((isError ? Color.red : Color.green).opacity(0.32), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.18), radius: 14, x: 0, y: 6)
    }
}

public struct EmptyStateCard<Action: View>: View {
    let icon: String
    let title: String
    let subtitle: String
    let action: Action

    public init(
        icon: String,
        title: String,
        subtitle: String,
        @ViewBuilder action: () -> Action = { EmptyView() }
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.action = action()
    }

    public var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.10))
                    .frame(width: 64, height: 64)
                Image(systemName: icon)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(Color.accentColor.opacity(0.85))
            }
            Text(title)
                .font(.title3.weight(.semibold))
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            action
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 52)
        .padding(.horizontal, 24)
    }
}
