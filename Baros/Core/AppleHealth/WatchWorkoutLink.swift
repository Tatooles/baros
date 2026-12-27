import BarosCore
import Foundation
import HealthKit
import WatchConnectivity

/// The iPhone side of the Baros Watch link (ADR 0005, "Watch writer"): launches the Watch app into a
/// workout, holds its mirrored session, and carries messages over the mirrored session and
/// WatchConnectivity. It never touches the mirrored session's builder. `WatchLaunchHandshake` makes the
/// launch decisions; this class feeds it events and carries out its effects.
@MainActor
final class WatchWorkoutLink: NSObject, AppleHealthWatchLinking {
    /// A launch that hasn't been matched to a ready Watch session, persisted before HealthKit is asked so it
    /// survives a relaunch.
    private static let unresolvedLaunchKey = "Baros.AppleHealth.unresolvedWatchLaunchAt"

    private let healthStore: HKHealthStore
    private let defaults: UserDefaults
    private var handshake = WatchLaunchHandshake()
    private var activationFailed = false
    /// The latest mirrored session, which replies and commands travel over.
    private var mirroredSession: (id: WatchLaunchHandshake.MirrorID, session: HKWorkoutSession)?
    /// Every mirrored session not yet ended, so the handshake's choice of mirror can be reached.
    private var mirrors: [WatchLaunchHandshake.MirrorID: HKWorkoutSession] = [:]
    private var latestRest: WatchWorkoutMessage?
    private var launchTimeout: Task<Void, Never>?
    private var launchResult: (@MainActor (AppleHealthWatchLaunchResult) -> Void)?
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

    var availability: AppleHealthWatchAvailability {
        guard WCSession.isSupported() else { return .unavailable }
        let session = WCSession.default
        guard session.activationState == .activated else {
            return activationFailed ? .activationFailed : .activating
        }
        return session.isPaired && session.isWatchAppInstalled ? .available : .unavailable
    }

    /// Ready only when a freshly launched Watch session reports `readyForClaim`; an older session that
    /// reconnects meanwhile doesn't count.
    func prepareWatchSession(_ completion: @escaping @MainActor (AppleHealthWatchLaunchResult) -> Void) {
        guard launchResult == nil else {
            completion(.failed(.earlierLaunchUnresolved))
            return
        }
        launchResult = completion
        let unresolved = defaults.object(forKey: Self.unresolvedLaunchKey) as? Date
        dispatch(.launchRequested(at: .now, unresolvedSince: unresolved, availability: availability))
    }

    func cancelLaunch() {
        dispatch(.cancelled(at: .now))
    }

    func sendClaim(workoutID: UUID, startedAt: Date, token: UUID, syncVersion: Int64) {
        dispatch(.claimRequested(workoutID: workoutID, startedAt: startedAt, token: token, syncVersion: syncVersion))
    }

    func send(_ command: AppleHealthWatchCommand) {
        dispatch(.commandSent(workoutID: command.workoutID))
        send(.command(command))
    }

    /// Replay the latest dates (including a clear) on connection, never a queue of past timers.
    func updateRest(_ snapshot: WatchRestSnapshot?) {
        latestRest = snapshot.map { .rest($0, updatedAt: .now) }
        resendRest()
    }

    private func resendRest() {
        if let latestRest { sendNow(latestRest, over: nil) }
    }

    /// Replies and commands: over the mirrored session when connected, and durable ones also queued with
    /// WatchConnectivity unless an identical transfer is already waiting.
    func send(_ message: WatchWorkoutMessage) {
        if let session = mirroredSession?.session, let data = message.encoded() {
            Task { try? await session.sendToRemoteWorkoutSession(data: data) }
        }
        guard message.isDurable, let data = message.encoded(), availability == .available else { return }
        let session = WCSession.default
        let isQueued = session.outstandingUserInfoTransfers.contains {
            ($0.userInfo[WatchWorkoutMessage.userInfoKey] as? Data) == data
        }
        if !isQueued {
            session.transferUserInfo([WatchWorkoutMessage.userInfoKey: data])
        }
    }

    private func dispatch(_ event: WatchLaunchEvent) {
        for effect in handshake.handle(event) {
            perform(effect)
        }
    }

    private func perform(_ effect: WatchLaunchEffect) {
        switch effect {
        case let .startWatchApp(requestedAt):
            LaunchTimings.begin(at: requestedAt)
            Task { [weak self, healthStore] in
                do {
                    try await healthStore.startWatchApp(toHandle: HealthKitWorkoutRecorder.workoutConfiguration)
                    LaunchTimings.mark("launchReturned")
                } catch {
                    LaunchTimings.mark("launchError")
                    self?.dispatch(.watchAppLaunchFailed(requestedAt: requestedAt))
                }
            }
        case let .armTimeout(requestedAt, delay):
            // Counts from the request, even while the system launch call is still pending (Apple doesn't
            // bound how long it takes).
            launchTimeout?.cancel()
            launchTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                dispatch(.timedOut(requestedAt: requestedAt, at: .now))
            }
        case .cancelTimeout:
            launchTimeout?.cancel()
            launchTimeout = nil
        case let .storeUnresolvedLaunch(date):
            if let date {
                defaults.set(date, forKey: Self.unresolvedLaunchKey)
            } else {
                defaults.removeObject(forKey: Self.unresolvedLaunchKey)
            }
        case let .sendNow(message, mirror):
            sendNow(message, over: mirror)
        case let .finished(result):
            if result == .failed(.timedOut) { LaunchTimings.mark("timedOut") }
            let completion = launchResult
            launchResult = nil
            completion?(result)
        }
    }

    /// Over the mirrored session and WatchConnectivity `sendMessage`, for messages that matter only now.
    private func sendNow(_ message: WatchWorkoutMessage, over mirror: WatchLaunchHandshake.MirrorID?) {
        guard let data = message.encoded() else { return }
        switch message {
        case .claim: LaunchTimings.mark("claimSent")
        case .abandonLaunch(_, _, false?): LaunchTimings.mark("cancelled")
        case .declineClaim(_, true?): LaunchTimings.mark("lateReadyDeclined")
        default: break
        }
        if let session = mirror.flatMap({ mirrors[$0] }) ?? mirroredSession?.session {
            Task { try? await session.sendToRemoteWorkoutSession(data: data) }
        }
        guard WCSession.isSupported() else { return }
        let connectivity = WCSession.default
        if connectivity.activationState == .activated, connectivity.isReachable {
            connectivity.sendMessage([WatchWorkoutMessage.userInfoKey: data], replyHandler: nil, errorHandler: nil)
        }
    }

    private func adopt(_ session: HKWorkoutSession) {
        LaunchTimings.mark("mirrorAdopted")
        let id = WatchLaunchHandshake.MirrorID()
        mirroredSession = (id, session)
        mirrors[id] = session
        session.delegate = self
        dispatch(.mirrorAdopted(id))
        resendRest()
    }

    private func receive(_ data: Data, from session: HKWorkoutSession?) {
        guard let message = try? WatchWorkoutMessage(data: data) else { return }
        switch message {
        case .launchFailed:
            LaunchTimings.mark("launchFailed")
        case let .readyForClaim(_, sessionStartedAt):
            LaunchTimings.mark("readyReceived", watchSessionStartedAt: sessionStartedAt)
        default:
            onMessage?(message)
            return
        }
        let mirror = session.flatMap { session in mirrors.first { $0.value === session }?.key }
        dispatch(.received(message, over: mirror, at: .now))
    }

    private func dropMirroredSession(_ session: HKWorkoutSession) {
        guard let id = mirrors.first(where: { $0.value === session })?.key else { return }
        mirrors[id] = nil
        if mirroredSession?.id == id { mirroredSession = nil }
        dispatch(.mirrorEnded(id))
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
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        let failed = activationState == .notActivated
        Task { @MainActor in
            self.activationFailed = failed
            self.dispatch(.activationChanged(self.availability, at: .now))
            if self.availability == .available { self.resendRest() }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor in self.resendRest() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor in
            self.activationFailed = false
            WCSession.default.activate()
        }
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
/// where start-up time goes on a real iPhone and Watch. Developer Diagnostics shows them. Release builds
/// record nothing.
@MainActor
enum LaunchTimings {
    #if DEBUG
    static let key = "Baros.Debug.watchLaunchTimings"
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
