import BarosCore
import Foundation
import HealthKit
import WatchConnectivity

/// The iPhone side of the Baros Watch link (ADR 0005, "Watch writer"): launches the Watch app into a
/// workout, holds its mirrored session, and carries messages over the mirrored session and
/// WatchConnectivity. It never touches the mirrored session's builder.
@MainActor
final class WatchWorkoutLink: NSObject, AppleHealthWatchLinking {
    /// How long to wait for the Watch's mirrored session after the launch request. A Watch left at home
    /// fails the launch quickly; a slow Watch past this falls back to the iPhone (before any claim).
    private static let mirrorTimeout: Duration = .seconds(20)

    private let healthStore: HKHealthStore
    private var mirroredSession: HKWorkoutSession?
    /// While a launch waits, the first session that reports `readyForClaim`; the claim goes to exactly it.
    private var isAwaitingReadiness = false
    private var launchRequestedAt = Date.distantFuture
    /// A launch that hasn't been matched to a ready Watch session, persisted before HealthKit is asked so it
    /// survives a relaunch. Its Watch session may still report ready, so for a while a new launch can't tell
    /// whose readiness it is; the iPhone records the workout itself instead.
    private static let unresolvedLaunchKey = "Baros.AppleHealth.unresolvedWatchLaunchAt"
    /// Well past the Watch's 45 s claim deadline. Apple doesn't bound how late a launch can arrive, so a
    /// launch delayed past this could still be mistaken for the next one (see #464).
    private static let abandonedLaunchQuarantine: TimeInterval = 5 * 60
    private let defaults: UserDefaults
    /// Allows for clock differences between iPhone and Watch.
    private static let clockTolerance: TimeInterval = 5
    private var readySession: (sessionID: UUID, session: HKWorkoutSession)?
    /// The mirrored session adopted while the current launch waited, if any.
    private var launchMirror: HKWorkoutSession?
    /// The last claim sent. The Watch repeats readiness until a claim arrives, so readiness from the
    /// claimed session means the claim was lost: it's sent again (the Watch binds a claim only once).
    private var lastClaim: (workoutID: UUID, sessionID: UUID, message: WatchWorkoutMessage)?
    /// The Watch reported that this launch couldn't start a session, so none can follow.
    private var didLaunchFail = false
    /// The workout ended while this launch waited.
    private var didCancelLaunch = false
    /// Called on the main actor with each message from the Watch.
    var onMessage: ((WatchWorkoutMessage) -> Void)?

    init(healthStore: HKHealthStore, defaults: UserDefaults = .standard) {
        self.healthStore = healthStore
        self.defaults = defaults
        super.init()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
        // Must be set at launch so a mirrored session started while the app wasn't running is delivered.
        healthStore.workoutSessionMirroringStartHandler = { [weak self] session in
            Task { @MainActor in self?.adopt(session) }
        }
    }

    var isWatchAvailable: Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        return session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
    }

    /// Ready only when a freshly launched Watch session reports `readyForClaim`; an older session that
    /// reconnects meanwhile doesn't count.
    func prepareWatchSession(workoutID: UUID) async -> Bool {
        if let unresolved = defaults.object(forKey: Self.unresolvedLaunchKey) as? Date,
           Date.now.timeIntervalSince(unresolved) < Self.abandonedLaunchQuarantine {
            return false
        }
        readySession = nil
        launchMirror = nil
        didLaunchFail = false
        didCancelLaunch = false
        isAwaitingReadiness = true
        launchRequestedAt = .now
        LaunchTimings.begin(at: launchRequestedAt)
        defaults.set(launchRequestedAt, forKey: Self.unresolvedLaunchKey)
        defer { isAwaitingReadiness = false }
        // The timeout counts from the request, and a cancel ends the wait, even while the system launch
        // call itself is still pending (Apple doesn't bound how long it takes).
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: Self.mirrorTimeout)
        let launchRequestedAt = launchRequestedAt
        Task { [weak self, healthStore] in
            do {
                try await healthStore.startWatchApp(toHandle: HealthKitWorkoutRecorder.workoutConfiguration)
                LaunchTimings.mark("launchReturned")
            } catch {
                // A definite launch failure (for example, the Watch is out of range): no session can follow.
                LaunchTimings.mark("launchError")
                guard let self, self.isAwaitingReadiness, self.launchRequestedAt == launchRequestedAt else { return }
                self.didLaunchFail = true
            }
        }
        while readySession == nil, !didLaunchFail, !didCancelLaunch, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if didLaunchFail, readySession == nil {
            // The Watch said no session will follow: record on the iPhone now, with no quarantine.
            defaults.removeObject(forKey: Self.unresolvedLaunchKey)
            return false
        }
        if didCancelLaunch || readySession == nil {
            LaunchTimings.mark(didCancelLaunch ? "cancelled" : "timedOut")
            readySession = nil
            // Tell this launch's session, if it exists, to end: the iPhone records the workout itself.
            sendNow(.abandonLaunch(requestedAt: launchRequestedAt, abandonedAt: .now))
            if launchMirror != nil {
                // This launch's session already started and was just told to end; no later one can follow.
                defaults.removeObject(forKey: Self.unresolvedLaunchKey)
            } else {
                // Abandoned with no session yet: quarantine from now, so a late one has time to discard itself.
                defaults.set(Date.now, forKey: Self.unresolvedLaunchKey)
            }
            return false
        }
        defaults.removeObject(forKey: Self.unresolvedLaunchKey)
        return true
    }

    func cancelLaunch() {
        guard isAwaitingReadiness else { return }
        didCancelLaunch = true
    }

    func sendClaim(workoutID: UUID, startedAt: Date, token: UUID, syncVersion: Int64) async {
        guard let (sessionID, session) = readySession else { return }
        readySession = nil
        let claim = WatchWorkoutMessage.claim(
            workoutID: workoutID, startedAt: startedAt, token: token, syncVersion: syncVersion, sessionID: sessionID
        )
        lastClaim = (workoutID, sessionID, claim)
        sendNow(claim, over: session)
        LaunchTimings.mark("claimSent")
    }

    func send(_ command: AppleHealthWatchCommand) {
        if lastClaim?.workoutID == command.workoutID { lastClaim = nil }
        let message: WatchWorkoutMessage = switch command {
        case let .finish(workoutID, token, endedAt): .finish(workoutID: workoutID, token: token, endedAt: endedAt)
        case let .discard(workoutID, token): .discard(workoutID: workoutID, token: token)
        }
        send(message)
    }

    /// Replies and commands: over the mirrored session when connected, and durable ones also queued with
    /// WatchConnectivity unless an identical transfer is already waiting.
    func send(_ message: WatchWorkoutMessage) {
        Task { await sendOverMirror(message) }
        guard message.isDurable, let data = message.encoded(), isWatchAvailable else { return }
        let session = WCSession.default
        let isQueued = session.outstandingUserInfoTransfers.contains {
            ($0.userInfo[WatchWorkoutMessage.userInfoKey] as? Data) == data
        }
        if !isQueued {
            session.transferUserInfo([WatchWorkoutMessage.userInfoKey: data])
        }
    }

    /// Over the mirrored session and WatchConnectivity `sendMessage`, for messages that matter only now.
    private func sendNow(_ message: WatchWorkoutMessage, over mirror: HKWorkoutSession? = nil) {
        guard let data = message.encoded() else { return }
        if let session = mirror ?? launchMirror ?? mirroredSession {
            Task { try? await session.sendToRemoteWorkoutSession(data: data) }
        }
        let connectivity = WCSession.default
        if WCSession.isSupported(), connectivity.activationState == .activated, connectivity.isReachable {
            connectivity.sendMessage([WatchWorkoutMessage.userInfoKey: data], replyHandler: nil, errorHandler: nil)
        }
    }

    private func sendOverMirror(_ message: WatchWorkoutMessage) async {
        guard let mirroredSession, let data = message.encoded() else { return }
        try? await mirroredSession.sendToRemoteWorkoutSession(data: data)
    }

    private func adopt(_ session: HKWorkoutSession) {
        LaunchTimings.mark("mirrorAdopted")
        mirroredSession = session
        if isAwaitingReadiness { launchMirror = session }
        session.delegate = self
    }

    private func receive(_ data: Data, from session: HKWorkoutSession?) {
        guard let message = WatchWorkoutMessage(data: data) else { return }
        if case let .launchFailed(attemptedAt) = message {
            LaunchTimings.mark("launchFailed")
            let isThisLaunch = attemptedAt >= launchRequestedAt.addingTimeInterval(-Self.clockTolerance)
            if isAwaitingReadiness, readySession == nil, isThisLaunch { didLaunchFail = true }
            return
        }
        if case let .readyForClaim(sessionID, sessionStartedAt) = message {
            LaunchTimings.mark("readyReceived", watchSessionStartedAt: sessionStartedAt)
            // The Watch repeats readiness every second until it's claimed.
            if readySession?.sessionID == sessionID { return }
            if let lastClaim, lastClaim.sessionID == sessionID {
                sendNow(lastClaim.message, over: session)
                return
            }
            // Only a session started by this launch counts. Anything else (for example, an earlier launch
            // that timed out) is declined, and that Watch session discards.
            let isThisLaunch = sessionStartedAt >= launchRequestedAt.addingTimeInterval(-Self.clockTolerance)
            // A claim goes only to readiness that arrives over the mirror adopted during this launch; a mirror
            // from a launch already given up on is declined, even if its start time looks recent.
            let isThisLaunchsMirror = session != nil && session === launchMirror
            if isAwaitingReadiness, readySession == nil, isThisLaunch, session == nil {
                // Over WatchConnectivity: wait for the repeat over this launch's mirror.
            } else if isAwaitingReadiness, readySession == nil, isThisLaunch, isThisLaunchsMirror, let session {
                readySession = (sessionID, session)
            } else {
                // Declined over every channel, since a session that never mirrored only hears WatchConnectivity.
                sendNow(.declineClaim(sessionID: sessionID), over: session)
            }
            return
        }
        onMessage?(message)
    }

    private func dropMirroredSession(_ session: HKWorkoutSession) {
        if mirroredSession === session { mirroredSession = nil }
        if launchMirror === session { launchMirror = nil }
        if readySession?.session === session { readySession = nil }
    }
}

extension WatchWorkoutLink: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {
        guard toState == .ended else { return }
        Task { @MainActor in self.dropMirroredSession(workoutSession) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {}

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        Task { @MainActor in data.forEach { self.receive($0, from: workoutSession) } }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: (any Error)?) {
        // The mirrored session is no longer valid; durable commands still go through WatchConnectivity.
        Task { @MainActor in self.dropMirroredSession(workoutSession) }
    }
}

extension WatchWorkoutLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {}

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        #if DEBUG
        if let event = userInfo[WatchDiagnostics.userInfoKey] as? String {
            Task { @MainActor in WatchDiagnostics.store(event) }
            return
        }
        #endif
        guard let data = userInfo[WatchWorkoutMessage.userInfoKey] as? Data else { return }
        Task { @MainActor in self.receive(data, from: nil) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let data = message[WatchWorkoutMessage.userInfoKey] as? Data else { return }
        Task { @MainActor in self.receive(data, from: nil) }
    }
}

/// Debug builds keep the last few Watch launches' timings (seconds after the launch request), to show
/// where start-up time goes on a real iPhone and Watch. Release builds record nothing.
@MainActor
private enum LaunchTimings {
    #if DEBUG
    private static let key = "Baros.Debug.watchLaunchTimings"
    private static var startedAt: Date?
    private static var current: [String: String] = [:]

    static func begin(at date: Date) {
        startedAt = date
        current = ["requestedAt": date.formatted(.iso8601)]
        save()
    }

    static func mark(_ event: String, watchSessionStartedAt: Date? = nil) {
        guard let startedAt, current[event] == nil else { return }
        current[event] = String(format: "%.2f", Date.now.timeIntervalSince(startedAt))
        if let watchSessionStartedAt {
            current["watchSessionStarted"] = String(format: "%.2f", watchSessionStartedAt.timeIntervalSince(startedAt))
        }
        save()
    }

    private static func save() {
        var all = UserDefaults.standard.array(forKey: key) as? [[String: String]] ?? []
        if let index = all.lastIndex(where: { $0["requestedAt"] == current["requestedAt"] }) {
            all[index] = current
        } else {
            all.append(current)
        }
        UserDefaults.standard.set(Array(all.suffix(10)), forKey: key)
    }
    #else
    static func begin(at date: Date) {}
    static func mark(_ event: String, watchSessionStartedAt: Date? = nil) {}
    #endif
}
