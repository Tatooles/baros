import SwiftUI

/// Shows the Apple Health permission sheet to people who already save workouts, when an update needs
/// access they were never asked for (ADR 0005, "Permissions"). It waits until no workout is in progress
/// and nothing else is on screen.
struct AppleHealthAccessPrompt: ViewModifier {
    let isIdle: Bool
    @Environment(AppleHealthController.self) private var controller
    @Environment(\.scenePhase) private var scenePhase
    @State private var anchor = PresentationAnchor()

    func body(content: Content) -> some View {
        content
            .background { PresentationProbe(anchor: anchor).frame(width: 0, height: 0) }
            .task(id: canAsk) {
                guard canAsk, await controller.needsAddedAccess() else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    if anchor.isUnobstructed {
                        await controller.requestAddedAccess()
                        return
                    }
                }
            }
    }

    private var canAsk: Bool {
        isIdle && scenePhase == .active && controller.isEnabled
    }
}
