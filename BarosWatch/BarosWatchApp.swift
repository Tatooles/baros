import HealthKit
import SwiftUI
import UserNotifications
import WatchKit

/// The Baros Watch companion (ADR 0005): live heart rate and elapsed time for a workout started on
/// the iPhone. Logging stays on the iPhone.
@main
struct BarosWatchApp: App {
    @WKApplicationDelegateAdaptor private var appDelegate: WatchAppDelegate

    var body: some Scene {
        WindowGroup {
            WatchWorkoutView(manager: .shared)
        }
    }
}

final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// The iPhone started a Baros workout with `startWatchApp`.
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { @MainActor in
            await WatchWorkoutManager.shared.start(configuration: workoutConfiguration)
        }
    }

    /// The app relaunched while its workout session was still running.
    func handleActiveWorkoutRecovery() {
        Task { @MainActor in
            await WatchWorkoutManager.shared.recover()
        }
    }
}

extension WatchAppDelegate: UNUserNotificationCenterDelegate {
    /// The iPhone's "Rest over" notification arrived while this app is on screen, where watchOS silences it
    /// by default. Show it unless the Watch has this rest and buzzes for it itself.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        await MainActor.run { WatchWorkoutManager.shared.rest?.interval == nil ? [.banner, .sound] : [] }
    }
}
