import BarosCore
import SwiftData
import SwiftUI

/// Asks the Apple Health recorder for a pass whenever committed workout state may have changed:
/// a workout starts, finishes, or is discarded or edited, the Current Owner changes, or the app
/// returns to the foreground. The recorder reads saved records itself (ADR 0005).
private struct AppleHealthIntegrationModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(CurrentOwnerCoordinator.self) private var currentOwnerCoordinator
    @Environment(RestTimerCoordinator.self) private var restTimer
    let controller: AppleHealthController
    let activeSessionID: UUID?

    func body(content: Content) -> some View {
        let rest = activeSessionID.map { WatchRestSnapshot(workoutID: $0, period: restTimer.current) }
        content
            .onChange(of: rest, initial: true) { _, rest in
                controller.updateWatchRest(rest)
            }
            .onChange(of: activeSessionID, initial: true) { _, _ in
                controller.requestReconciliation()
            }
            // Includes a synced edit or tombstone for an older workout.
            .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { notification in
                guard PreviousSetsCacheSaveChanges(notification: notification).touchesWorkouts else { return }
                controller.requestReconciliation()
            }
            .onChange(of: currentOwnerCoordinator.state) { _, _ in
                controller.requestReconciliation()
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                controller.requestReconciliation()
            }
    }
}

extension View {
    func appleHealthIntegration(
        controller: AppleHealthController,
        activeSessionID: UUID?
    ) -> some View {
        modifier(AppleHealthIntegrationModifier(
            controller: controller,
            activeSessionID: activeSessionID
        ))
    }
}
