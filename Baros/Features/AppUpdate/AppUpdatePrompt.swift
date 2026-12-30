import SwiftUI

struct AppUpdatePrompt: ViewModifier {
    let isIdle: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var service = AppUpdateService.live()
    @State private var anchor = PresentationAnchor()
    @State private var presentedOffer: AppUpdateOffer?

    func body(content: Content) -> some View {
        content
            .background { PresentationProbe(anchor: anchor).frame(width: 0, height: 0) }
            .task(id: scenePhase) {
                if scenePhase == .active { await service.check() }
            }
            .onChange(of: isIdle) { _, idle in
                if !idle { presentedOffer = nil }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { presentedOffer = nil }
            }
            .onChange(of: service.offer) { _, offer in
                if offer == nil { presentedOffer = nil }
            }
            .task(id: canOffer) {
                guard canOffer else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard canOffer, let offer = service.offer else { return }
                    if anchor.isUnobstructed {
                        presentedOffer = offer
                        return
                    }
                }
            }
            .alert("Update available", isPresented: Binding(
                get: { presentedOffer != nil },
                set: { if !$0 { presentedOffer = nil } }
            ), presenting: presentedOffer) { offer in
                Button("Update") {
                    service.didChooseUpdate()
                    openURL(offer.url)
                }
                Button("Later", role: .cancel) { service.later(offer) }
            } message: { offer in
                Text("Baros \(offer.version) is available on the App Store.")
            }
    }

    private var canOffer: Bool {
        isIdle && scenePhase == .active && service.offer != nil && presentedOffer == nil
    }
}
