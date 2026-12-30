import BarosCore
import Foundation
import HealthKit
import WatchConnectivity

/// Carries `WatchWorkoutMessage`s between the Watch and the iPhone: over the mirrored workout session when
/// there is one, and over WatchConnectivity.
@MainActor
final class WatchMessaging: NSObject {
    var onMessage: ((WatchWorkoutMessage) -> Void)?

    override init() {
        super.init()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    var isReachable: Bool { WCSession.default.isReachable }

    func send(_ message: WatchWorkoutMessage, over mirror: HKWorkoutSession?) {
        guard let data = message.encoded() else { return }
        if let mirror {
            Task { try? await mirror.sendToRemoteWorkoutSession(data: data) }
        }
        if message.isDurable, WCSession.default.activationState == .activated {
            WCSession.default.transferUserInfo([WatchWorkoutMessage.userInfoKey: data])
        }
    }

    func sendNow(_ message: WatchWorkoutMessage) {
        guard WCSession.default.activationState == .activated, WCSession.default.isReachable,
              let data = message.encoded() else { return }
        WCSession.default.sendMessage([WatchWorkoutMessage.userInfoKey: data], replyHandler: nil, errorHandler: nil)
    }

    /// A message from the mirrored session or WatchConnectivity.
    func receive(_ data: Data) {
        do {
            onMessage?(try WatchWorkoutMessage(data: data))
        } catch .unsupportedVersion(let version) {
            WatchDiagnostics.log("message ignored: unsupported version \(version)")
        } catch {}
    }
}

extension WatchMessaging: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        Task { @MainActor in WatchDiagnostics.flush() }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard let data = userInfo[WatchWorkoutMessage.userInfoKey] as? Data else { return }
        Task { @MainActor in self.receive(data) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let data = message[WatchWorkoutMessage.userInfoKey] as? Data else { return }
        Task { @MainActor in self.receive(data) }
    }
}
