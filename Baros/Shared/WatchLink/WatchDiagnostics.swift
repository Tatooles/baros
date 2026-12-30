import Foundation
import WatchConnectivity

/// Debug builds only: the Watch app's launch steps and Health recordings, relayed to the iPhone so they can be read off the
/// phone on a real device (the Watch's own logs aren't reachable there). Release builds send nothing.
enum WatchDiagnostics {
    static let userInfoKey = "baros.watchDiagnostic"
    static let storeKey = "Baros.Debug.watchEvents"

    /// On the Watch: queue one event for the iPhone. `transferUserInfo` delivers it even if the iPhone
    /// isn't reachable right now.
    @MainActor
    static func log(_ event: String) {
        #if DEBUG && os(watchOS)
        guard WCSession.isSupported() else { return }
        pending.append("\(Date.now.formatted(.iso8601)) \(event)")
        flush()
        #endif
    }

    /// Sends lines held while WatchConnectivity was still activating (a cold launch logs before that).
    @MainActor
    static func flush() {
        #if DEBUG && os(watchOS)
        guard WCSession.default.activationState == .activated else { return }
        for line in pending {
            WCSession.default.transferUserInfo([userInfoKey: line])
        }
        pending = []
        #endif
    }

    @MainActor private static var pending: [String] = []

    /// On the iPhone: keep the last 200 events.
    static func store(_ event: String) {
        #if DEBUG && os(iOS)
        var events = UserDefaults.standard.stringArray(forKey: storeKey) ?? []
        events.append(event)
        UserDefaults.standard.set(Array(events.suffix(200)), forKey: storeKey)
        #endif
    }
}
