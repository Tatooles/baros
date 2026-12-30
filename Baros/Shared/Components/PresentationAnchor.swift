import SwiftUI
import UIKit

/// Tells whether anything is presented over the app's window, or being presented or dismissed, so a prompt
/// that nobody asked for waits its turn.
@MainActor
final class PresentationAnchor {
    fileprivate weak var view: UIView?
    var isUnobstructed: Bool {
        guard let window = view?.window, window.isKeyWindow,
              let root = window.rootViewController else { return false }
        func isIdle(_ controller: UIViewController) -> Bool {
            controller.presentedViewController == nil && !controller.isBeingPresented
                && !controller.isBeingDismissed && controller.transitionCoordinator == nil
                && controller.children.allSatisfy(isIdle)
        }
        return isIdle(root)
    }
}

struct PresentationProbe: UIViewRepresentable {
    let anchor: PresentationAnchor
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.view = view
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) { anchor.view = uiView }
}
