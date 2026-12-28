import BarosCore
import SwiftUI

struct RestSetDivider: View {
    let slot: RestTimerSlot
    let timer: RestTimerCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let period = slot.period {
                RestRow(period: period, timer: timer)
                    .id(period.rest.id)
                    .transition(.opacity)
                    .onScrollVisibilityChange(threshold: 0.6) { visible in
                        timer.reportInlineVisibility(visible, restID: period.rest.id)
                    }
                    .onDisappear { timer.reportInlineVisibility(false, restID: period.rest.id) }
            } else {
                Color.clear.frame(height: 1)
            }
        }
        .animation(restTimerReducesMotion(reduceMotion) ? nil : .snappy(duration: 0.25), value: slot.period?.rest.id)
    }
}

private struct RestRow: View {
    let period: RestTimerPeriod
    let timer: RestTimerCoordinator
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        Group {
            if period.rest.wasSkipped {
                HStack {
                    Text("Rest skipped").foregroundStyle(AppTheme.textSecondary)
                    Spacer(minLength: 4)
                    RestUndoButton(period: period, timer: timer)
                }
            } else if period.isFinished {
                Label("Rest over", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(AppTheme.brandAccentForeground)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TimelineView(.periodic(from: period.rest.startedAt, by: 1)) { timeline in
                    let layout = size.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                        : AnyLayout(HStackLayout(spacing: 6))
                    layout {
                        HStack(spacing: 6) {
                            Image(systemName: "timer")
                                .foregroundStyle(AppTheme.brandAccentForeground)
                            RestTimeText(period: period, date: timeline.date)
                        }
                        .font(.subheadline.weight(.semibold))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Rest timer")
                        .accessibilityIdentifier("RestTimerValue")
                        .accessibilityValue(restSpokenValue(period, at: timeline.date))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)

                        RestActions(period: period, timer: timer)
                    }
                    .overlay(alignment: .bottom) {
                        Capsule()
                            .fill(AppTheme.subtleBorder)
                            .overlay {
                                Capsule().fill(AppTheme.brandAccentFill)
                                    .scaleEffect(x: period.rest.remainingFraction(at: timeline.date), y: 1, anchor: .leading)
                            }
                            .frame(height: 2.5)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .font(.footnote.weight(.semibold))
        .frame(minHeight: 44)
        .padding(.bottom, 4)
    }
}

struct RestUndoButton: View {
    let period: RestTimerPeriod
    let timer: RestTimerCoordinator

    var body: some View {
        Button {
            timer.undoSkip(restID: period.rest.id)
        } label: {
            Text("Undo")
                .foregroundStyle(AppTheme.brandAccentForeground)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Undo skip rest")
        .accessibilityIdentifier("UndoSkipRestButton")
    }
}

private struct RestActions: View {
    let period: RestTimerPeriod
    let timer: RestTimerCoordinator
    var inHeader = false
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        HStack(spacing: inHeader ? 2 : 8) {
            adjustButton("−15", label: "Subtract 15 seconds", seconds: -15)
            if inHeader {
                RestTimerBadge(period: period, timer: timer, expanded: true)
            }
            adjustButton("+15", label: "Add 15 seconds", seconds: 15)
            if size.isAccessibilitySize && !inHeader { Spacer(minLength: 0) }
            Button {
                guard timer.current === period else { return }
                timer.skip()
            } label: {
                Text("Skip")
                    .foregroundStyle(AppTheme.textPrimary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Skip rest")
            .accessibilityIdentifier("SkipRestButton")
        }
        .buttonStyle(.plain)
        .foregroundStyle(AppTheme.brandAccentForeground)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func adjustButton(_ title: String, label: String, seconds: TimeInterval) -> some View {
        Button {
            guard timer.current === period else { return }
            timer.adjust(by: seconds)
        } label: {
            Text(title)
                .monospacedDigit()
                .padding(.horizontal, inHeader ? 0 : 8)
                .padding(.vertical, 5)
                .frame(minWidth: inHeader ? 44 : 48, minHeight: 32)
                .background(inHeader ? .clear : AppTheme.setFieldWell, in: RoundedRectangle(cornerRadius: 10))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }
}

struct RestHeaderControls: View {
    let period: RestTimerPeriod
    let timer: RestTimerCoordinator

    var body: some View {
        Group {
            if period.rest.wasSkipped {
                HStack(spacing: 8) {
                    Text("Rest skipped")
                    RestUndoButton(period: period, timer: timer)
                }
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12)
            } else {
                RestActions(period: period, timer: timer, inHeader: true)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 4)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

struct RestTimerBadge: View {
    let period: RestTimerPeriod
    let timer: RestTimerCoordinator
    var expanded = false

    var body: some View {
        TimelineView(.periodic(from: period.rest.startedAt, by: 1)) { timeline in
            Button {
                timer.toggleControls()
            } label: {
                if expanded {
                    RestTimeText(period: period, date: timeline.date)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "hourglass")
                        RestTimeText(period: period, date: timeline.date)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.brandAccentForeground)
                    .padding(.horizontal, 14)
                    .frame(minWidth: 44, minHeight: 44)
                    .glassEffect(.regular.tint(AppTheme.brandAccentMuted).interactive(), in: .capsule)
                    .contentShape(Capsule())
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(expanded ? "RestControlsTimeButton" : "RestTimerHeaderBadge")
            .accessibilityLabel("Rest timer")
            .accessibilityHint(expanded ? "Hides rest controls." : "Shows controls to adjust or skip rest.")
            .accessibilityValue(restSpokenValue(period, at: timeline.date))
        }
    }
}

private func restSpokenValue(_ period: RestTimerPeriod, at date: Date) -> String {
    period.isFinished
        ? "Rest over"
        : Duration.seconds(period.rest.remainingSeconds(at: date))
            .formatted(.units(allowed: [.minutes, .seconds], width: .wide))
}

private struct RestTimeText: View {
    let period: RestTimerPeriod
    let date: Date

    var body: some View {
        Group {
            if period.isFinished {
                Image(systemName: "checkmark")
            } else {
                let seconds = period.rest.remainingSeconds(at: date)
                Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                    .monospacedDigit()
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }
}

struct RestTimerLifecycleObserver: View {
    let session: WorkoutSession?
    let timer: RestTimerCoordinator
    let ownerState: CurrentOwnerCoordinator.State

    var body: some View {
        let state = RestTimerLifecycleState(session: session, rest: timer.restForReconciliation, ownerState: ownerState)
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: state, initial: true) { _, _ in
                timer.reconcile(with: session, ownerState: ownerState)
            }
    }
}

struct RestTimerLifecycleState: Equatable {
    let restID: UUID?
    let sessionID: UUID?
    let ownerState: CurrentOwnerCoordinator.State
    let starterIsEligible: Bool

    init(session: WorkoutSession?, rest: WorkoutRest?, ownerState: CurrentOwnerCoordinator.State) {
        restID = rest?.id
        sessionID = session?.id
        self.ownerState = ownerState
        guard let rest, let session else {
            starterIsEligible = false
            return
        }
        starterIsEligible = rest.starterIsCompleted(in: session)
    }
}

/// The system environment value is read-only. This Debug-only launch hook lets
/// UI tests exercise the same motion policy without changing Simulator settings.
func restTimerReducesMotion(_ systemValue: Bool) -> Bool {
    #if DEBUG
        systemValue || ProcessInfo.processInfo.arguments.contains("--uitest-reduce-motion")
    #else
        systemValue
    #endif
}
