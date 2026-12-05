import BarosCore
import Foundation
import HealthKit
import Observation
import WatchConnectivity

/// The Watch writer (ADR 0005). It owns the primary workout session that the iPhone launches, mirrors
/// it to the iPhone, and saves only on a `finish` that names the token from the iPhone's claim.
/// `WatchWorkoutState` makes every decision; this class feeds it HealthKit and WatchConnectivity
/// callbacks and carries out the effects it returns.
@MainActor
@Observable
final class WatchWorkoutManager: NSObject {
    static let shared = WatchWorkoutManager()

    private static let stopTimeout: Duration = .seconds(10)
    /// How long a new launch waits for the previous session to finish saving or closing.
    private static let previousSessionTimeout: Duration = .seconds(5)
    /// When this Watch build was made, to tell from the diagnostics whether the Watch app updated.
    private static let buildStamp: String = {
        guard let url = Bundle.main.executableURL,
              let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        else { return "unknown" }
        return date.formatted(.iso8601)
    }()

    private var state: WatchWorkoutState
    /// Debug builds' `--uitest-watch-recording` screen, shown until something happens.
    private var uiTestRecording: (startDate: Date, heartRate: Int)?

    var phase: WatchWorkoutState.ScreenPhase { uiTestRecording == nil ? state.screenPhase : .recording }
    var startDate: Date? { uiTestRecording?.startDate ?? state.startDate }
    var heartRate: Int? { uiTestRecording?.heartRate ?? state.heartRate }

    @ObservationIgnored private let store = WatchWorkoutStore()
    @ObservationIgnored private let healthStore = HKHealthStore()
    @ObservationIgnored private var session: HKWorkoutSession?
    /// The last session this app ended. HealthKit closes it asynchronously, and a new session started
    /// before it reaches `.ended` can fail to start or to mirror.
    @ObservationIgnored private var closingSession: HKWorkoutSession?
    @ObservationIgnored private var builder: HKLiveWorkoutBuilder?
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored private var timers: [WatchWorkoutTimer: Task<Void, Never>] = [:]

    override private init() {
        state = store.loadState()
        super.init()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
        #if DEBUG
        // `--uitest-watch-recording` shows the recording screen with fixed values for screenshots,
        // since simulators can't run the paired iPhone and Watch together here.
        if ProcessInfo.processInfo.arguments.contains("--uitest-watch-recording") {
            uiTestRecording = (startDate: .now.addingTimeInterval(-754), heartRate: 132)
        }
        #endif
    }

    // MARK: Lifecycle

    /// Launched by the iPhone with `startWatchApp`. Starts the session and mirroring, then tells the iPhone
    /// it's ready for a claim.
    func start(configuration: HKWorkoutConfiguration) async {
        let attemptedAt = Date.now
        WatchDiagnostics.log("launch: start, phase \(phase), build \(Self.buildStamp), reachable \(WCSession.default.isReachable)")
        uiTestRecording = nil
        // A session that's saving or setting up gets a moment to finish first.
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: Self.previousSessionTimeout)
        while state.isSavingOrSettingUp, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        dispatch(.launchRequested(at: attemptedAt))
        guard state.phase == .idle else { return } // A claimed session is still running.
        while let closing = closingSession, closing.state != .ended, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        closingSession = nil
        let session: HKWorkoutSession
        do {
            session = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
        } catch {
            WatchDiagnostics.log("launch: session init failed: \(error)")
            dispatch(.sessionStartFailed(attemptedAt: attemptedAt))
            return
        }
        let builder = session.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: configuration)
        let sessionID = UUID()
        let startedAt = Date.now
        adopt(session, builder)
        session.prepare()
        session.startActivity(with: startedAt)
        dispatch(.sessionStarted(sessionID: sessionID, at: startedAt))
        let isMirrored = await startMirroring(session)
        dispatch(.mirroringFinished(sessionID: sessionID, succeeded: isMirrored, attemptedAt: attemptedAt))
    }

    /// Mirroring can fail briefly while the previous mirrored session tears down; one retry covers it.
    private func startMirroring(_ session: HKWorkoutSession) async -> Bool {
        for attempt in 0..<2 {
            guard self.session === session else { return false }
            do {
                try await session.startMirroringToCompanionDevice()
                return true
            } catch {
                WatchDiagnostics.log("launch: mirroring attempt \(attempt + 1) failed: \(error)")
                if attempt == 0 { try? await Task.sleep(for: .seconds(1)) }
            }
        }
        return false
    }

    /// After a crash or relaunch (`handleActiveWorkoutRecovery`): reattach, re-mirror, and ask the iPhone.
    func recover() async {
        uiTestRecording = nil
        guard state.phase == .idle else {
            dispatch(.recoverySkipped)
            return
        }
        guard let session = try? await healthStore.recoverActiveWorkoutSession() else {
            dispatch(.nothingRecovered)
            return
        }
        let builder = session.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: session.workoutConfiguration)
        adopt(session, builder)
        isStopped = session.state == .stopped
        let sessionID = UUID()
        dispatch(.sessionRecovered(sessionID: sessionID, startedAt: builder.startDate, at: .now))
        guard state.phase.session?.id == sessionID else { return } // Never claimed, so it was discarded.
        try? await session.startMirroringToCompanionDevice()
        dispatch(.recoveredSessionMirrored(sessionID: sessionID))
    }

    /// The End button.
    func endFromWatch() {
        uiTestRecording = nil
        dispatch(.endTapped(at: .now))
    }

    // MARK: Effects

    private func dispatch(_ event: WatchWorkoutEvent) {
        for effect in state.handle(event) {
            perform(effect)
        }
    }

    private func perform(_ effect: WatchWorkoutEffect) {
        switch effect {
        case let .setUp(sessionID, startedAt, workoutID, syncVersion):
            guard let builder else { return }
            Task {
                let succeeded = await Self.setUp(builder, startedAt: startedAt, workoutID: workoutID, syncVersion: syncVersion)
                dispatch(.setUpFinished(sessionID: sessionID, succeeded: succeeded))
            }
        case let .finish(claim, endedAt):
            Task {
                guard let outcome = await finish(at: endedAt) else { return }
                dispatch(.sessionFinished(claim, outcome))
            }
        case .discardSession:
            discardSession()
        case let .send(message):
            send(message)
        case let .sendNow(message):
            sendNow(message)
        case let .storeClaim(claim):
            store.store(claim)
        case .clearStoredClaim:
            store.store(nil as WatchClaim?)
        case .rememberOutcome:
            store.store(state.outcomes)
        case let .armTimer(timer, delay):
            timers[timer]?.cancel()
            timers[timer] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                timers[timer] = nil
                dispatch(.timerFired(timer))
            }
        case let .cancelTimers(cancelled):
            for timer in cancelled {
                timers.removeValue(forKey: timer)?.cancel()
            }
        case let .log(line):
            WatchDiagnostics.log(line)
        }
    }

    // MARK: HealthKit

    private static func setUp(
        _ builder: HKLiveWorkoutBuilder,
        startedAt: Date,
        workoutID: UUID,
        syncVersion: Int64
    ) async -> Bool {
        do {
            try await builder.beginCollection(at: startedAt)
            try await builder.addMetadata([
                HKMetadataKeySyncIdentifier: workoutID.uuidString.lowercased(),
                HKMetadataKeySyncVersion: NSNumber(value: syncVersion),
            ])
            return true
        } catch {
            return false
        }
    }

    /// Stops the session at `endedAt`, saves it, and ends it. `nil` if there's no session.
    private func finish(at endedAt: Date) async -> AppleHealthWatchOutcome? {
        guard let session, let builder else { return nil }
        session.stopActivity(with: endedAt)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: Self.stopTimeout)
        while !isStopped, session.state != .stopped, session.state != .ended, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        var outcome = AppleHealthWatchOutcome.failed
        if isStopped || session.state == .stopped {
            do {
                try await builder.endCollection(at: endedAt)
                outcome = try await builder.finishWorkout() == nil ? .savedWhileLocked : .saved
            } catch {
                outcome = .failed
            }
        }
        session.end()
        closingSession = session
        if outcome == .failed { builder.discardWorkout() }
        // Only let go of the session this finish started with.
        if self.session === session {
            self.session = nil
            self.builder = nil
        }
        return outcome
    }

    private func discardSession() {
        session?.end()
        closingSession = session
        builder?.discardWorkout()
        session = nil
        builder = nil
    }

    private func adopt(_ session: HKWorkoutSession, _ builder: HKLiveWorkoutBuilder) {
        self.session = session
        self.builder = builder
        session.delegate = self
        builder.delegate = self
        isStopped = false
    }

    private func sessionChanged(_ session: HKWorkoutSession, to state: HKWorkoutSessionState) {
        guard session === self.session else { return }
        if state == .stopped { isStopped = true }
    }

    private func sessionFailed(_ session: HKWorkoutSession) {
        guard session === self.session else { return }
        dispatch(.sessionFailed(at: .now))
    }

    private func collectedHeartRate(from builder: HKLiveWorkoutBuilder) {
        guard
            builder === self.builder,
            let statistics = builder.statistics(for: HKQuantityType(.heartRate)),
            let quantity = statistics.mostRecentQuantity()
        else { return }
        let beatsPerMinute = Int(quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute())).rounded())
        dispatch(.heartRateCollected(
            beatsPerMinute: beatsPerMinute, measuredAt: statistics.mostRecentQuantityDateInterval()?.end, at: .now
        ))
    }

    // MARK: Messages

    /// Over the mirrored session when there is one, and durable messages also queued with WatchConnectivity.
    private func send(_ message: WatchWorkoutMessage) {
        guard let data = message.encoded() else { return }
        if let session {
            Task { try? await session.sendToRemoteWorkoutSession(data: data) }
        }
        if message.isDurable, WCSession.isSupported(), WCSession.default.activationState == .activated {
            WCSession.default.transferUserInfo([WatchWorkoutMessage.userInfoKey: data])
        }
    }

    /// WatchConnectivity `sendMessage`, for messages that matter only while the iPhone is reachable.
    private func sendNow(_ message: WatchWorkoutMessage) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isReachable,
              let data = message.encoded() else { return }
        WCSession.default.sendMessage([WatchWorkoutMessage.userInfoKey: data], replyHandler: nil, errorHandler: nil)
    }

    private func receive(_ data: Data) {
        do {
            dispatch(.received(try WatchWorkoutMessage(data: data)))
        } catch .unsupportedVersion(let version) {
            WatchDiagnostics.log("message ignored: unsupported version \(version)")
        } catch {}
    }
}

extension WatchWorkoutManager: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {
        Task { @MainActor in self.sessionChanged(workoutSession, to: toState) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        Task { @MainActor in self.sessionFailed(workoutSession) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        Task { @MainActor in data.forEach(self.receive) }
    }
}

extension WatchWorkoutManager: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        guard collectedTypes.contains(HKQuantityType(.heartRate)) else { return }
        Task { @MainActor in self.collectedHeartRate(from: workoutBuilder) }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
}

extension WatchWorkoutManager: WCSessionDelegate {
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
