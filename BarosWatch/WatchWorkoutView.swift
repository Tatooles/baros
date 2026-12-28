import SwiftUI

/// One screen: heart rate, elapsed time, iPhone rest countdown, and End. Nothing is logged here.
struct WatchWorkoutView: View {
    let manager: WatchWorkoutManager
    @State private var isConfirmingEnd = false

    var body: some View {
        switch manager.phase {
        case .idle:
            VStack(spacing: 6) {
                Text("Baros")
                    .font(.headline)
                Text("Start a workout on your iPhone.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .accessibilityIdentifier("BarosWatchIdle")
        case .waitingForClaim:
            // Not recording yet: a session the iPhone never claims ends without saving, so it mustn't look live.
            VStack(spacing: 8) {
                ProgressView()
                Text("Starting…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .recording, .ending:
            workout
        case .recordingOnIPhone:
            // The iPhone gave up waiting for the Watch and records this workout itself (#553). The idle screen
            // would ask the person to start a workout they already started.
            ScrollView {
                VStack(spacing: 6) {
                    Image(systemName: "iphone")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("Recording on your iPhone")
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    Text("Your iPhone is saving this workout to Health.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("OK") { manager.dismissNotice() }
                        .accessibilityIdentifier("BarosWatchRecordingOnIPhoneOK")
                }
            }
            .accessibilityIdentifier("BarosWatchRecordingOnIPhone")
        }
    }

    private var workout: some View {
        // Tick on the same second boundaries as the iPhone rest timer.
        let start = manager.rest?.interval?.start ?? manager.startDate ?? .now
        return TimelineView(.periodic(from: start, by: 1)) { timeline in
            if let rest = manager.rest?.countdown(at: timeline.date) {
                VStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "stopwatch")
                            .accessibilityHidden(true)
                        elapsed(at: timeline.date)
                    }
                    .font(.system(.footnote, design: .rounded).weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.trailing, 54)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8)
                    .padding(.top, 12)

                    restDial(seconds: rest.seconds, fraction: rest.fraction)
                    endButton
                }
                .ignoresSafeArea(edges: .top)
            } else {
                VStack(spacing: 10) {
                    elapsed(at: timeline.date)
                        .font(.system(.title2, design: .rounded).weight(.semibold).monospacedDigit())
                    heartRate()
                    endButton
                }
            }
        }
        .confirmationDialog(
            "End on Watch?",
            isPresented: $isConfirmingEnd
        ) {
            Button("End", role: .destructive) { manager.endFromWatch() }
        } message: {
            Text("Finish the workout on your iPhone to save it to Health. Ending here saves only if your iPhone has already finished it.")
        }
    }

    @ViewBuilder
    private func elapsed(at date: Date) -> some View {
        if let startDate = manager.startDate {
            let time = Self.elapsed(from: startDate, to: date)
            Text(time).accessibilityLabel("Elapsed time \(time)")
        }
    }

    private func heartRate(compact: Bool = false) -> some View {
        HStack(spacing: compact ? 4 : 6) {
            Image(systemName: "heart.fill")
                .foregroundStyle(.red)
            Text(manager.heartRate.map(String.init) ?? "--")
                .font(.system(compact ? .title3 : .largeTitle, design: .rounded).weight(.semibold).monospacedDigit())
                .contentTransition(.numericText())
            Text("BPM")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(manager.heartRate.map { "Heart rate \($0) beats per minute" } ?? "Heart rate unavailable")
    }

    private var endButton: some View {
        Button("End", role: .destructive) {
            isConfirmingEnd = true
        }
        .disabled(manager.phase == .ending)
        .accessibilityIdentifier("BarosWatchEnd")
    }

    private func restDial(seconds: Int, fraction: Double) -> some View {
        let blue = Color(red: 0.30, green: 0.58, blue: 1)
        return GeometryReader { geometry in
            let size = geometry.size
            let stroke = StrokeStyle(lineWidth: min(8, size.width * 0.045), lineCap: .round)
            ZStack {
                RestDial()
                    .stroke(blue.opacity(0.28), style: stroke)
                    .overlay {
                        RestDial().trim(from: 0, to: fraction).stroke(blue, style: stroke)
                    }
                    .padding(.horizontal, 7)
                    .padding(.top, 9)
                    .padding(.bottom, 5)
                    .accessibilityHidden(true)
                Text("Rest")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(blue)
                    .frame(width: size.width * 0.25, height: 18)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                        .font(.system(size: min(size.width * 0.29, size.height * 0.39), weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(blue)
                        .accessibilityLabel("Rest remaining")
                        .accessibilityValue(Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))
                    heartRate(compact: true)
                        .font(.footnote)
                        .frame(height: size.height * 0.21)
                }
                .padding(.horizontal, size.width * 0.14)
                .padding(.top, 17)
                .padding(.bottom, 11)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
        }
    }

    private static func elapsed(from start: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remainder = seconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, remainder)
            : String(format: "%02d:%02d", minutes, remainder)
    }
}

/// Clockwise from just after the label, leaving a gap for “Rest” at the top.
private struct RestDial: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 0.67, y: 0))
        path.addCurve(to: CGPoint(x: 1, y: 0.5), control1: CGPoint(x: 0.92, y: 0.02), control2: CGPoint(x: 1, y: 0.2))
        path.addCurve(to: CGPoint(x: 0.6, y: 1), control1: CGPoint(x: 1, y: 0.87), control2: CGPoint(x: 0.87, y: 1))
        path.addLine(to: CGPoint(x: 0.4, y: 1))
        path.addCurve(to: CGPoint(x: 0, y: 0.5), control1: CGPoint(x: 0.13, y: 1), control2: CGPoint(x: 0, y: 0.87))
        path.addCurve(to: CGPoint(x: 0.33, y: 0), control1: CGPoint(x: 0, y: 0.2), control2: CGPoint(x: 0.08, y: 0.02))
        return path.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width, y: rect.height))
    }
}
