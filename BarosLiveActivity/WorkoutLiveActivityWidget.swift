import ActivityKit
import SwiftUI
import WidgetKit

struct WorkoutLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WorkoutLiveActivityAttributes.self) { context in
            WorkoutLiveActivityLockScreenView(context: context)
                .widgetURL(WorkoutLiveActivityLink.url(for: context.attributes.workoutID))
                .activityBackgroundTint(LiveActivityPalette.surface)
                .activitySystemActionForegroundColor(LiveActivityPalette.foreground)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        WorkoutLiveActivityMark(size: 20, trimHorizontal: true)
                        WorkoutLiveActivityStateKicker(
                            isResting: context.isResting,
                            isLuminanceReduced: false,
                            compact: true
                        )
                    }
                    .padding(.leading, 10)
                    .padding(.top, 4)
                    .accessibilityHidden(true)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    if context.isResting {
                        WorkoutLiveActivitySecondaryElapsed(
                            startedAt: context.attributes.startedAt,
                            restEndsAt: context.state.restEndsAt,
                            isLuminanceReduced: false,
                            font: .caption.monospacedDigit().weight(.medium)
                        )
                        .padding(.trailing, 10)
                        .padding(.top, 4)
                        .accessibilityHidden(true)
                    }
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .bottom, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(context.state.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(LiveActivityPalette.foreground)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                WorkoutLiveActivityTimer(context: context)
                                    .font(.system(size: 30, weight: .bold).monospacedDigit())
                                    .tracking(-0.6)
                                    .foregroundStyle(LiveActivityPalette.foreground)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .layoutPriority(1)

                            VStack(alignment: .center, spacing: 4) {
                                Text("SETS")
                                    .font(.caption2.weight(.semibold))
                                    .tracking(0.8)
                                    .foregroundStyle(LiveActivityPalette.secondary)
                                    .lineLimit(1)

                                WorkoutLiveActivityProgressDial(
                                    completed: context.state.completedSetCount,
                                    total: context.state.totalSetCount,
                                    diameter: 44,
                                    lineWidth: 4,
                                    isMuted: context.isResting,
                                    isLuminanceReduced: false
                                )
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }

                        if let interval = context.restInterval {
                            WorkoutLiveActivityRestBar(
                                interval: interval,
                                isLuminanceReduced: false
                            )
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                    .environment(\.colorScheme, .dark)
                    .workoutLiveActivityActionAccessibility(context: context)
                }
            } compactLeading: {
                WorkoutLiveActivityRestMark(context: context, size: 20)
                    .environment(\.colorScheme, .dark)
                    .accessibilityHidden(true)
            } compactTrailing: {
                WorkoutLiveActivityTimer(context: context)
                    .font(.footnote.monospacedDigit().weight(.semibold))
                    .foregroundStyle(
                        context.isResting
                            ? LiveActivityPalette.accentForeground
                            : LiveActivityPalette.foreground
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: context.isResting ? 40 : 54, alignment: .trailing)
                    .workoutLiveActivityActionAccessibility(context: context)
            } minimal: {
                WorkoutLiveActivityRestMark(context: context, size: 20)
                    .environment(\.colorScheme, .dark)
                    .workoutLiveActivityActionAccessibility(context: context)
            }
            .widgetURL(WorkoutLiveActivityLink.url(for: context.attributes.workoutID))
            .keylineTint(LiveActivityPalette.accentForeground)
        }
    }
}

private enum LiveActivityPalette {
    static let surface = BarosAdaptiveColor.fixed(0x09121D)
    static let foreground = BarosAdaptiveColor.fixed(0xF3EBE7)
    static let secondary = BarosAdaptiveColor.fixed(0xF3EBE7, alpha: 0.70)
    static let dimmedForeground = BarosAdaptiveColor.fixed(0xF3EBE7, alpha: 0.85)
    static let dimmedSecondary = BarosAdaptiveColor.fixed(0xF3EBE7, alpha: 0.52)
    static let track = BarosAdaptiveColor.fixed(0xF3EBE7, alpha: 0.15)
    static let dimmedTrack = BarosAdaptiveColor.fixed(0xF3EBE7, alpha: 0.08)
    static let accentFill = BarosAdaptiveColor.fixed(0x1768E5)
    static let dimmedAccentFill = BarosAdaptiveColor.fixed(0x4D94FF, alpha: 0.68)
    static let accentForeground = BarosAdaptiveColor.fixed(0x4D94FF)
    static let dimmedAccentForeground = BarosAdaptiveColor.fixed(0x4D94FF, alpha: 0.85)
    static let restingRingFill = BarosAdaptiveColor.fixed(0xF3EBE7, alpha: 0.50)
    static let dimmedRestingRingFill = BarosAdaptiveColor.fixed(0xF3EBE7, alpha: 0.42)

    static let hairline = LinearGradient(
        colors: [
            Color.white.opacity(0.14),
            Color.white.opacity(0.05),
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}

private struct WorkoutLiveActivityLockScreenView: View {
    let context: ActivityViewContext<WorkoutLiveActivityAttributes>
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @ScaledMetric(relativeTo: .largeTitle) private var scaledHeroTimerSize: CGFloat = 40

    private var primaryColor: Color {
        isLuminanceReduced ? LiveActivityPalette.dimmedForeground : LiveActivityPalette.foreground
    }

    private var secondaryColor: Color {
        isLuminanceReduced ? LiveActivityPalette.dimmedSecondary : LiveActivityPalette.secondary
    }

    private var heroTimerSize: CGFloat {
        min(max(scaledHeroTimerSize, 36), 44)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                WorkoutLiveActivityMark(
                    size: dynamicTypeSize.isAccessibilitySize ? 28 : 24,
                    trimHorizontal: true
                )

                Text(context.state.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(primaryColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if context.isResting && !dynamicTypeSize.isAccessibilitySize {
                    WorkoutLiveActivitySecondaryElapsed(
                        startedAt: context.attributes.startedAt,
                        restEndsAt: context.state.restEndsAt,
                        isLuminanceReduced: isLuminanceReduced,
                        font: .footnote.monospacedDigit().weight(.medium)
                    )
                    .layoutPriority(1)
                }
            }

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 5) {
                        WorkoutLiveActivityStateKicker(
                            isResting: context.isResting,
                            isLuminanceReduced: isLuminanceReduced,
                            compact: false
                        )
                        .fixedSize()

                        if context.isResting && dynamicTypeSize.isAccessibilitySize {
                            WorkoutLiveActivityInlineTotalElapsed(
                                startedAt: context.attributes.startedAt,
                                restEndsAt: context.state.restEndsAt,
                                isLuminanceReduced: isLuminanceReduced
                            )
                        }
                    }

                    WorkoutLiveActivityTimer(context: context)
                        .font(.system(size: heroTimerSize, weight: .bold).monospacedDigit())
                        .tracking(-0.8)
                        .foregroundStyle(primaryColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .multilineTextAlignment(.leading)
                        .padding(.top, 2)

                    if !dynamicTypeSize.isAccessibilitySize {
                        Group {
                            if let interval = context.restInterval {
                                WorkoutLiveActivityRestBar(
                                    interval: interval,
                                    isLuminanceReduced: isLuminanceReduced
                                )
                            } else {
                                Color.clear
                                    .frame(height: 4)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)

                if dynamicTypeSize.isAccessibilitySize {
                    accessibilitySetSummary
                } else {
                    VStack(alignment: .center, spacing: 4) {
                        Text("SETS")
                            .font(.caption2.weight(.semibold))
                            .tracking(0.8)
                            .foregroundStyle(secondaryColor)
                            .lineLimit(1)

                        WorkoutLiveActivityProgressDial(
                            completed: context.state.completedSetCount,
                            total: context.state.totalSetCount,
                            diameter: 54,
                            lineWidth: 4.5,
                            isMuted: context.isResting,
                            isLuminanceReduced: isLuminanceReduced
                        )
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
            }

            if dynamicTypeSize.isAccessibilitySize, let interval = context.restInterval {
                WorkoutLiveActivityRestBar(
                    interval: interval,
                    isLuminanceReduced: isLuminanceReduced
                )
                .padding(.top, -4)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .overlay {
            if !isLuminanceReduced {
                ContainerRelativeShape()
                    .strokeBorder(LiveActivityPalette.hairline, lineWidth: 1)
                    .accessibilityHidden(true)
            }
        }
        .environment(\.colorScheme, .dark)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .workoutLiveActivityActionAccessibility(context: context)
    }

    @ViewBuilder
    private var accessibilitySetSummary: some View {
        if context.state.totalSetCount == 0 {
            Text("No sets yet")
                .font(.footnote.weight(.medium))
                .foregroundStyle(secondaryColor)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
        } else {
            VStack(alignment: .trailing, spacing: 2) {
                Text("SETS")
                    .font(.caption2.weight(.semibold))
                    .tracking(0.8)
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)

                let completedText = Text("\(context.state.completedSetCount)")
                    .font(.title3.weight(.bold).monospacedDigit())
                    .foregroundStyle(primaryColor)
                let totalText = Text("/\(context.state.totalSetCount)")
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(secondaryColor)

                Text("\(completedText)\(totalText)")
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .contentTransition(.numericText())
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}

private extension ActivityViewContext where Attributes == WorkoutLiveActivityAttributes {
    var isResting: Bool { state.restEndsAt != nil && !isStale }

    var restCountdownInterval: ClosedRange<Date>? {
        guard isResting, let end = state.restEndsAt else { return nil }
        return min(state.restStartedAt ?? attributes.startedAt, end)...end
    }

    var restInterval: ClosedRange<Date>? {
        guard isResting, let start = state.restStartedAt, let end = state.restEndsAt else { return nil }
        return min(start, end)...end
    }
}

private struct WorkoutLiveActivityStateKicker: View {
    let isResting: Bool
    let isLuminanceReduced: Bool
    let compact: Bool

    private var accentColor: Color {
        isLuminanceReduced ? LiveActivityPalette.dimmedAccentForeground : LiveActivityPalette.accentForeground
    }

    private var secondaryColor: Color {
        isLuminanceReduced ? LiveActivityPalette.dimmedSecondary : LiveActivityPalette.secondary
    }

    var body: some View {
        HStack(spacing: compact ? 4 : 5) {
            if isResting {
                Image(systemName: "hourglass")
                    .font(compact ? .system(size: 9, weight: .semibold) : .caption2.weight(.semibold))
                    .imageScale(compact ? .medium : .small)
                    .foregroundStyle(accentColor)
                Text("REST")
                    .font(.caption2.weight(.semibold))
                    .tracking(compact ? 0.6 : 0.8)
                    .foregroundStyle(accentColor)
                    .lineLimit(1)
            } else {
                Circle()
                    .fill(accentColor)
                    .frame(width: compact ? 5 : 6, height: compact ? 5 : 6)
                Text("ELAPSED")
                    .font(.caption2.weight(.semibold))
                    .tracking(compact ? 0.6 : 0.8)
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
            }
        }
    }
}

private struct WorkoutLiveActivityInlineTotalElapsed: View {
    let startedAt: Date
    let restEndsAt: Date?
    let isLuminanceReduced: Bool

    private var color: Color {
        isLuminanceReduced ? LiveActivityPalette.dimmedSecondary : LiveActivityPalette.secondary
    }

    private var showsHours: Bool {
        (restEndsAt ?? .distantFuture).timeIntervalSince(startedAt) >= 3_600
    }

    var body: some View {
        HStack(spacing: 4) {
            Text("·")
                .fixedSize()
            Text("Total")
                .fixedSize()
            Text(
                timerInterval: startedAt...Date.distantFuture,
                countsDown: false,
                showsHours: showsHours
            )
            .multilineTextAlignment(.leading)
        }
        .font(.caption2.monospacedDigit().weight(.medium))
        .foregroundStyle(color)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

private struct WorkoutLiveActivitySecondaryElapsed: View {
    let startedAt: Date
    let restEndsAt: Date?
    let isLuminanceReduced: Bool
    let font: Font
    @ScaledMetric(relativeTo: .footnote) private var shortTimerWidth: CGFloat = 38
    @ScaledMetric(relativeTo: .footnote) private var longTimerWidth: CGFloat = 58

    private var color: Color {
        isLuminanceReduced ? LiveActivityPalette.dimmedSecondary : LiveActivityPalette.secondary
    }

    private var showsHours: Bool {
        (restEndsAt ?? .distantFuture).timeIntervalSince(startedAt) >= 3_600
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(
                timerInterval: startedAt...Date.distantFuture,
                countsDown: false,
                showsHours: showsHours
            )
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: showsHours ? longTimerWidth : shortTimerWidth, alignment: .trailing)

            Text("total")
                .fixedSize()
        }
        .font(font)
        .foregroundStyle(color)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

private struct WorkoutLiveActivityRestBar: View {
    let interval: ClosedRange<Date>
    let isLuminanceReduced: Bool

    private var fillColor: Color {
        isLuminanceReduced ? LiveActivityPalette.dimmedAccentFill : LiveActivityPalette.accentFill
    }

    var body: some View {
        ProgressView(timerInterval: interval, countsDown: true) {
            EmptyView()
        } currentValueLabel: {
            EmptyView()
        }
        .progressViewStyle(.linear)
        .tint(fillColor)
        .frame(height: 4)
        .clipShape(Capsule())
        .opacity(isLuminanceReduced ? 0.90 : 1)
        .accessibilityHidden(true)
    }
}

private struct WorkoutLiveActivityTimer: View {
    let context: ActivityViewContext<WorkoutLiveActivityAttributes>

    var body: some View {
        if let interval = context.restCountdownInterval {
            Text(
                timerInterval: interval,
                countsDown: true,
                showsHours: false
            )
        } else {
            Text(
                timerInterval: context.attributes.startedAt...Date.distantFuture,
                countsDown: false,
                showsHours: true
            )
        }
    }
}

private struct WorkoutLiveActivityRestMark: View {
    let context: ActivityViewContext<WorkoutLiveActivityAttributes>
    let size: CGFloat

    var body: some View {
        if let interval = context.restInterval {
            ProgressView(timerInterval: interval, countsDown: true) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .progressViewStyle(.circular)
            .tint(LiveActivityPalette.accentForeground)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "hourglass")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(LiveActivityPalette.foreground)
            }
        } else {
            WorkoutLiveActivityMark(size: size)
        }
    }
}

private struct WorkoutLiveActivityMark: View {
    let size: CGFloat
    var trimHorizontal = false

    var body: some View {
        ZStack {
            Image("BarosMark")
                .resizable()
                .scaledToFit()
            Image("BarosPlates")
                .resizable()
                .scaledToFit()
        }
        .frame(width: size, height: size)
        .frame(
            width: trimHorizontal ? size * 0.46 : size,
            height: trimHorizontal ? size * 0.78 : size
        )
        .accessibilityHidden(true)
    }
}

private struct WorkoutLiveActivityProgressDial: View {
    let completed: Int
    let total: Int
    let diameter: CGFloat
    let lineWidth: CGFloat
    let isMuted: Bool
    let isLuminanceReduced: Bool

    private var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(completed) / Double(total)))
    }

    private var primaryColor: Color {
        isLuminanceReduced ? LiveActivityPalette.dimmedForeground : LiveActivityPalette.foreground
    }

    private var secondaryColor: Color {
        isLuminanceReduced ? LiveActivityPalette.dimmedSecondary : LiveActivityPalette.secondary
    }

    private var trackColor: Color {
        isLuminanceReduced ? LiveActivityPalette.dimmedTrack : LiveActivityPalette.track
    }

    private var progressColor: Color {
        if isMuted {
            return isLuminanceReduced
                ? LiveActivityPalette.dimmedRestingRingFill
                : LiveActivityPalette.restingRingFill
        }
        return isLuminanceReduced
            ? LiveActivityPalette.dimmedAccentFill
            : LiveActivityPalette.accentFill
    }

    private var completedFontSize: CGFloat {
        diameter <= 48 ? 14 : 16
    }

    private var totalFontSize: CGFloat {
        diameter <= 48 ? 11 : 12
    }

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(trackColor, lineWidth: lineWidth)
                .accessibilityHidden(true)

            if total > 0 {
                Circle()
                    .inset(by: lineWidth / 2)
                    .trim(from: 0, to: fraction)
                    .stroke(
                        progressColor,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .accessibilityHidden(true)

                let completedText = Text("\(completed)")
                    .font(.system(size: completedFontSize, weight: .bold).monospacedDigit())
                    .foregroundStyle(primaryColor)
                let totalText = Text("/\(total)")
                    .font(.system(size: totalFontSize, weight: .semibold).monospacedDigit())
                    .foregroundStyle(secondaryColor)

                Text("\(completedText)\(totalText)")
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, lineWidth + 3)
                    .contentTransition(.numericText())
            } else {
                Text("–")
                    .font(.system(size: completedFontSize, weight: .medium))
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
            }
        }
        .frame(width: diameter, height: diameter)
    }
}

private enum WorkoutLiveActivityAccessibility {
    static func value(context: ActivityViewContext<WorkoutLiveActivityAttributes>) -> Text {
        let setsText = context.state.totalSetCount == 0
            ? "no sets yet"
            : "\(context.state.completedSetCount) of \(context.state.totalSetCount) sets complete"
        if let interval = context.restCountdownInterval {
            return Text("\(context.state.title), elapsed time \(timerInterval: context.attributes.startedAt...Date.distantFuture, countsDown: false, showsHours: true), rest time remaining \(timerInterval: interval, countsDown: true, showsHours: false), \(setsText)")
        }
        return Text("\(context.state.title), elapsed time \(timerInterval: context.attributes.startedAt...Date.distantFuture, countsDown: false, showsHours: true), \(setsText)")
    }
}

private extension View {
    func workoutLiveActivityActionAccessibility(
        context: ActivityViewContext<WorkoutLiveActivityAttributes>
    ) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel("Return to Workout")
            .accessibilityValue(WorkoutLiveActivityAccessibility.value(context: context))
            .accessibilityAddTraits(.isButton)
    }
}

#if DEBUG
private extension WorkoutLiveActivityAttributes {
    static var preview: WorkoutLiveActivityAttributes {
        WorkoutLiveActivityAttributes(
            workoutID: UUID(),
            startedAt: Date().addingTimeInterval(-318)
        )
    }
}

private extension WorkoutLiveActivityAttributes.ContentState {
    static var previewActive: Self {
        Self(title: "Upper Push", completedSetCount: 2, totalSetCount: 4)
    }

    static var previewResting: Self {
        let now = Date()
        return Self(
            title: "Upper Push",
            completedSetCount: 3,
            totalSetCount: 4,
            restStartedAt: now.addingTimeInterval(-12),
            restEndsAt: now.addingTimeInterval(78)
        )
    }

    static var previewZeroSets: Self {
        Self(title: "Workout", completedSetCount: 0, totalSetCount: 0)
    }

    static var previewComplete: Self {
        Self(title: "Upper Push", completedSetCount: 4, totalSetCount: 4)
    }

    static var previewLongTitle: Self {
        let now = Date()
        return Self(
            title: "Upper Body Hypertrophy & Arms",
            completedSetCount: 12,
            totalSetCount: 16,
            restStartedAt: now.addingTimeInterval(-25),
            restEndsAt: now.addingTimeInterval(65)
        )
    }
}

#Preview("Lock Screen", as: .content, using: WorkoutLiveActivityAttributes.preview) {
    WorkoutLiveActivityWidget()
} contentStates: {
    WorkoutLiveActivityAttributes.ContentState.previewActive
    WorkoutLiveActivityAttributes.ContentState.previewResting
    WorkoutLiveActivityAttributes.ContentState.previewZeroSets
    WorkoutLiveActivityAttributes.ContentState.previewComplete
    WorkoutLiveActivityAttributes.ContentState.previewLongTitle
}

#Preview("Dynamic Island Expanded", as: .dynamicIsland(.expanded), using: WorkoutLiveActivityAttributes.preview) {
    WorkoutLiveActivityWidget()
} contentStates: {
    WorkoutLiveActivityAttributes.ContentState.previewActive
    WorkoutLiveActivityAttributes.ContentState.previewResting
    WorkoutLiveActivityAttributes.ContentState.previewZeroSets
    WorkoutLiveActivityAttributes.ContentState.previewLongTitle
}

#Preview("Dynamic Island Compact", as: .dynamicIsland(.compact), using: WorkoutLiveActivityAttributes.preview) {
    WorkoutLiveActivityWidget()
} contentStates: {
    WorkoutLiveActivityAttributes.ContentState.previewActive
    WorkoutLiveActivityAttributes.ContentState.previewResting
}

#Preview("Dynamic Island Minimal", as: .dynamicIsland(.minimal), using: WorkoutLiveActivityAttributes.preview) {
    WorkoutLiveActivityWidget()
} contentStates: {
    WorkoutLiveActivityAttributes.ContentState.previewActive
    WorkoutLiveActivityAttributes.ContentState.previewResting
}
#endif
