import BarosCore
import Foundation
import HealthKit
import Observation
import WatchKit

/// The Watch writer (ADR 0005). It owns the primary workout session that the iPhone launches, mirrors
/// it to the iPhone, and saves only on a `finish` that names the token from the iPhone's claim.
/// `WatchWorkoutState` makes every decision; this class feeds it HealthKit and iPhone events and carries
/// out the effects it returns.
@MainActor
@Observable
final class WatchWorkoutManager {
    static let shared = WatchWorkoutManager()

    /// How long a new launch waits for the previous session to finish saving or closing.
    private static let previousSessionTimeout: Duration = .seconds(5)
    #if DEBUG
    /// When this Watch build was made, to tell from the diagnostics whether the Watch app updated. Debug
    /// only, like the diagnostics: release builds don't read file timestamps (a required-reason API).
    private static let buildStamp: String = {
        guard let url = Bundle.main.executableURL,
              let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        else { return "unknown" }
        return date.formatted(.iso8601)
    }()
    #endif

    private var state: WatchWorkoutState
    /// Debug builds' `--uitest-watch-recording` screen, shown until something happens.
    private var uiTestRecording: (startDate: Date, heartRate: Int, rest: WatchRestSnapshot?)?
    /// Debug builds' `--uitest-watch-recording-on-iphone` screen, shown until something happens.
    private var isUITestRecordingOnIPhone = false

    var phase: WatchWorkoutState.ScreenPhase {
        if uiTestRecording != nil { return .recording }
        if isUITestRecordingOnIPhone { return .recordingOnIPhone }
        return state.screenPhase
    }
    var startDate: Date? { uiTestRecording?.startDate ?? state.startDate }
    var rest: WatchRestSnapshot? { uiTestRecording?.rest ?? state.rest }
    var heartRate: Int? { uiTestRecording?.heartRate ?? state.heartRate }

    @ObservationIgnored private let store: WatchWorkoutStore
    @ObservationIgnored private let health = WatchHealthSession()
    @ObservationIgnored private let messaging = WatchMessaging()
    @ObservationIgnored private var timers: [WatchWorkoutTimer: Task<Void, Never>] = [:]
    @ObservationIgnored private var restAlert: Task<Void, Never>?
    /// The start or recovery running now. Both wait on HealthKit, so they run one at a time: otherwise
    /// one could act on a phase the other changed while it waited, and lose a claimed workout.
    @ObservationIgnored private var lifecycle: Task<Void, Never>?
    @ObservationIgnored private var saveCheck: Task<Void, Never>?

    private init() {
        let store = WatchWorkoutStore()
        self.store = store
        state = store.loadState()
        health.onFailure = { [weak self] reason in self?.dispatch(.sessionFailed(at: .now, reason: reason)) }
        health.onHeartRate = { [weak self] beatsPerMinute, measuredAt in
            self?.dispatch(.heartRateCollected(beatsPerMinute: beatsPerMinute, measuredAt: measuredAt, at: .now))
        }
        health.onRemoteData = { [weak self] data in data.forEach { self?.messaging.receive($0) } }
        messaging.onMessage = { [weak self] message in self?.dispatch(.received(message)) }
        #if DEBUG
        // `--uitest-watch-recording` shows the recording screen with fixed values for screenshots,
        // since simulators can't run the paired iPhone and Watch together here.
        if ProcessInfo.processInfo.arguments.contains("--uitest-watch-recording") {
            let now = Date.now
            let showsRest = ProcessInfo.processInfo.arguments.contains("--uitest-watch-rest")
            let interval = DateInterval(start: now.addingTimeInterval(-6), duration: 18)
            uiTestRecording = (now.addingTimeInterval(-754), 132,
                               showsRest ? WatchRestSnapshot(workoutID: UUID(), interval: interval) : nil)
        }
        isUITestRecordingOnIPhone = ProcessInfo.processInfo.arguments.contains("--uitest-watch-recording-on-iphone")
        #endif
    }

    /// Launched by the iPhone with `startWatchApp`. Starts the session and mirroring, then tells the iPhone
    /// it's ready for a claim.
    func start(configuration: HKWorkoutConfiguration) async {
        // Stamped on arrival, not when its turn comes: the iPhone matches a failure to its launch by this time.
        let attemptedAt = Date.now
        await afterLifecycle { await self.startNow(configuration: configuration, attemptedAt: attemptedAt) }
    }

    private func startNow(configuration: HKWorkoutConfiguration, attemptedAt: Date) async {
        // A kept claim's session may still be running, and starting a session would end it. Recovering it
        // first keeps that workout, and this launch then finds no room.
        if state.isAwaitingRecovery { await recoverNow() }
        #if DEBUG
        WatchDiagnostics.log("launch: start, phase \(phase), build \(Self.buildStamp), reachable \(messaging.isReachable)")
        #endif
        clearUITestScreens()
        // A session that's saving or setting up gets a moment to finish first.
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: Self.previousSessionTimeout)
        while state.isSavingOrSettingUp, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        dispatch(.launchRequested(at: attemptedAt))
        guard state.phase == .idle else { return } // A claimed session is still running.
        await health.waitForClosingSession(until: deadline)
        let startedAt = Date.now
        do {
            try health.start(configuration, at: startedAt)
        } catch {
            WatchDiagnostics.log("launch: session init failed: \(error)")
            dispatch(.sessionStartFailed(attemptedAt: attemptedAt))
            return
        }
        let sessionID = UUID()
        dispatch(.sessionStarted(sessionID: sessionID, at: startedAt))
        let isMirrored = await health.startMirroring()
        dispatch(.mirroringFinished(sessionID: sessionID, succeeded: isMirrored, attemptedAt: attemptedAt))
    }

    /// After a crash or relaunch (`handleActiveWorkoutRecovery`): reattach, re-mirror, and ask the iPhone.
    func recover() async {
        await afterLifecycle { await self.recoverNow() }
    }

    private func recoverNow() async {
        clearUITestScreens()
        // A session already running here was started or recovered after the relaunch, which settled recovery.
        guard state.phase.session == nil else { return }
        guard let recovered = await health.recover() else {
            dispatch(.nothingRecovered)
            // A launch waits for the answer, so its claim can't replace the kept one first.
            await saveCheck?.value
            return
        }
        let sessionID = UUID()
        dispatch(.sessionRecovered(sessionID: sessionID, startedAt: recovered.startDate, at: .now))
        // Not recording any more: never claimed, or a held command already ended it.
        guard case let .recording(session, _) = state.phase, session.id == sessionID else { return }
        // A launch waits for the mirror, so a late mirror can't displace its own.
        await health.mirrorRecoveredSession()
        dispatch(.recoveredSessionMirrored(sessionID: sessionID))
    }

    /// The End button.
    func endFromWatch() {
        clearUITestScreens()
        dispatch(.endTapped(at: .now))
    }

    /// OK on the "Recording on your iPhone" screen.
    func dismissNotice() {
        clearUITestScreens()
        dispatch(.noticeDismissed)
    }

    private func clearUITestScreens() {
        uiTestRecording = nil
        isUITestRecordingOnIPhone = false
    }

    private func afterLifecycle(_ work: @escaping @MainActor () async -> Void) async {
        let previous = lifecycle
        let current = Task {
            await previous?.value
            await work()
        }
        lifecycle = current
        await current.value
    }

    private func dispatch(_ event: WatchWorkoutEvent) {
        for effect in state.handle(event) {
            perform(effect)
        }
    }

    private func perform(_ effect: WatchWorkoutEffect) {
        switch effect {
        case let .setUp(sessionID, startedAt, workoutID, syncVersion):
            let setUp = health.setUp(startedAt: startedAt, workoutID: workoutID, syncVersion: syncVersion)
            Task { dispatch(.setUpFinished(sessionID: sessionID, failure: await setUp.value)) }
        case let .finish(claim, endedAt):
            Task {
                var result = await health.finish(at: endedAt)
                // A session recovered after a crash may already have been saved, and can't be saved again.
                if case .failure = result, await health.isSaved(claim.workoutID) == true { result = .success(.saved) }
                // A missing session must also move the state out of `.ending` for the next launch.
                dispatch(.sessionFinished(claim, result))
            }
        case .discardSession:
            health.discard()
        case let .checkForSave(claim):
            saveCheck = Task { dispatch(.saveChecked(claim, isSaved: await health.isSaved(claim.workoutID))) }
        case let .send(message):
            messaging.send(message, over: health.session)
        case let .sendNow(message):
            messaging.sendNow(message)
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
        case let .armRestAlert(end):
            restAlert?.cancel()
            restAlert = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                self?.dispatch(.restAlertDue(at: max(.now, end)))
            }
        case .playRestAlert:
            // Works with the wrist down because the workout session is running.
            WKInterfaceDevice.current().play(.notification)
            WatchDiagnostics.log("rest over: played alert")
        case let .log(line):
            WatchDiagnostics.log(line)
        }
    }
}
