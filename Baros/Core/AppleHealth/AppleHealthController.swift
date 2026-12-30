import BarosCore
import Foundation
import HealthKit
import Observation
import SwiftData

/// Owns the **Save Workouts to Apple Health** setting and the recorder that mirrors Active Workouts
/// into Apple Health (ADR 0005). Nothing in Baros waits on it.
@MainActor
@Observable
final class AppleHealthController {
    enum SettingState: Equatable {
        /// Health isn't available on this device; the setting is hidden.
        case unavailable
        case off
        case on
        /// The setting is on in Baros, but Health access to save workouts is off.
        case accessDenied
    }

    private(set) var isEnabled: Bool
    private(set) var authorization: AppleHealthAuthorization
    private(set) var isRequestingAccess = false
    /// Latest heart rate per Active Workout, for the workout header. Never stored or uploaded.
    private(set) var heartRates: [UUID: LiveHeartRate] = [:]

    @ObservationIgnored private let recorder: HealthKitWorkoutRecorder
    @ObservationIgnored private let watchLink: WatchWorkoutLink
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let reconciler: AppleHealthWorkoutReconciler
    @ObservationIgnored private let snapshotSource: SwiftDataAppleHealthSnapshotSource
    @ObservationIgnored private var hasAskedForAddedAccess = false

    init(
        container: ModelContainer,
        currentOwner: @escaping @MainActor () -> SwiftDataAppleHealthSnapshotSource.CurrentOwnerVisibility,
        healthStore: HKHealthStore = HKHealthStore(),
        defaults: UserDefaults = .standard
    ) {
        let recorder = HealthKitWorkoutRecorder(healthStore: healthStore)
        let watchLink = WatchWorkoutLink(healthStore: healthStore)
        self.recorder = recorder
        self.watchLink = watchLink
        self.defaults = defaults
        isEnabled = AppleHealthPreference.isEnabled(defaults: defaults)
        authorization = recorder.authorization()
        let snapshotSource = SwiftDataAppleHealthSnapshotSource(container: container, currentOwner: currentOwner)
        self.snapshotSource = snapshotSource
        reconciler = AppleHealthWorkoutReconciler(
            recorder: recorder,
            ledger: AppleHealthLedgerStore(defaults: defaults),
            snapshotSource: snapshotSource,
            watchLink: watchLink,
            isSettingEnabled: { [defaults] in AppleHealthPreference.isEnabled(defaults: defaults) },
            outcomeReporter: SentryAppleHealthOutcomeReporter()
        )
        recorder.onHeartRate = { [weak self] workoutID, reading in
            self?.heartRates[workoutID] = reading
        }
        recorder.onSessionEnded = { [weak self] workoutID in
            self?.heartRates[workoutID] = nil
        }
        watchLink.onMessage = { [weak self] message in
            self?.handle(message)
        }
        reconciler.recoverActiveSession()
    }

    /// The heart rate to show for this workout now, or `nil` to show nothing.
    func displayedHeartRate(for workoutID: UUID, at now: Date) -> Int? {
        #if DEBUG
        if let fixture = Self.uiTestHeartRate { return fixture }
        #endif
        return heartRates[workoutID]?.displayedBeatsPerMinute(at: now)
    }

    #if DEBUG
    /// `--uitest-heart-rate <bpm>` shows a fixed reading, since simulators have no heart-rate sensor.
    private static let uiTestHeartRate: Int? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--uitest-heart-rate"), arguments.indices.contains(index + 1) else {
            return nil
        }
        return Int(arguments[index + 1])
    }()
    #endif

    var settingState: SettingState {
        switch authorization {
        case .unavailable: .unavailable
        case .denied where isEnabled: .accessDenied
        default: isEnabled ? .on : .off
        }
    }

    /// Turning the setting on asks for Health access in context (ADR 0005, "Permissions").
    func setEnabled(_ enabled: Bool) async {
        guard enabled else {
            isEnabled = false
            AppleHealthPreference.setEnabled(false, defaults: defaults)
            requestReconciliation()
            return
        }
        refreshAuthorization()
        if AppleHealthAccessRequest.shouldAskWhenTurningOn(
            authorization: authorization, hasUnfinishedWorkout: hasUnfinishedWorkout
        ) {
            await requestAccess()
        }
        // The sheet failed or was dismissed without an answer: leave the setting off so it can be retried.
        guard authorization != .notDetermined, authorization != .unavailable else { return }
        isEnabled = true
        AppleHealthPreference.setEnabled(true, defaults: defaults)
        requestReconciliation()
    }

    /// Whether an update needs Health access this person was never asked for, and now is a time to ask.
    func needsAddedAccess() async -> Bool {
        guard mayAskForAddedAccess else { return false }
        return await recorder.needsAuthorizationRequest()
    }

    /// Asks for that access. It checks again first, because a workout can start after `needsAddedAccess`.
    func requestAddedAccess() async {
        guard mayAskForAddedAccess else { return }
        hasAskedForAddedAccess = true
        await requestAccess()
        requestReconciliation()
    }

    private var mayAskForAddedAccess: Bool {
        !isRequestingAccess && AppleHealthAccessRequest.shouldAskForAddedAccess(
            isSettingEnabled: isEnabled,
            authorization: recorder.authorization(),
            hasUnfinishedWorkout: hasUnfinishedWorkout,
            hasAskedThisLaunch: hasAskedForAddedAccess
        )
    }

    /// `nil` when the store can't say. Includes a workout the Current Owner can't see.
    private var hasUnfinishedWorkout: Bool? {
        try? snapshotSource.snapshots(includingWorkoutIDs: []).contains { $0.status == .active && !$0.isDeleted }
    }

    private func requestAccess() async {
        isRequestingAccess = true
        authorization = await recorder.requestAuthorization()
        isRequestingAccess = false
    }

    /// What deleting this workout from Baros does to its Health copy, for the delete confirmation.
    func copyDeletion(for workoutID: UUID) -> AppleHealthCopyDeletion {
        reconciler.copyDeletion(for: workoutID)
    }

    func updateWatchRest(_ snapshot: WatchRestSnapshot?) {
        watchLink.updateRest(snapshot)
    }

    /// Messages from the Baros Watch app (ADR 0005, "Watch writer").
    private func handle(_ message: WatchWorkoutMessage) {
        switch message {
        case let .acknowledged(workoutID, token, outcome, failure):
            heartRates[workoutID] = nil
            reconciler.handleWatchAcknowledgement(workoutID: workoutID, token: token, outcome: outcome, failure: failure)
        case let .statusRequest(workoutID, token, isEndRequest):
            if let command = reconciler.watchCommand(forStatusOf: workoutID, token: token, isEndRequest: isEndRequest) {
                watchLink.send(command)
            } else {
                watchLink.send(.continueRecording(workoutID: workoutID))
            }
        case let .heartRate(workoutID, beatsPerMinute, measuredAt):
            heartRates[workoutID] = LiveHeartRate(beatsPerMinute: beatsPerMinute, measuredAt: measuredAt)
        case .readyForClaim, .launchFailed:
            break // The launch handshake, which `WatchWorkoutLink` handles.
        case .declineClaim, .abandonLaunch, .claim, .command, .continueRecording, .rest:
            break // iPhone → Watch only.
        }
    }

    func refreshAuthorization() {
        authorization = recorder.authorization()
    }

    func requestReconciliation() {
        refreshAuthorization()
        reconciler.requestReconciliation()
    }
}

extension AppleHealthController: LocalDataResetObserving {
    func localDataResetWillBegin() {
        reconciler.localDataResetWillBegin()
    }

    func localDataResetDidEnd(succeeded: Bool) {
        reconciler.localDataResetDidEnd(succeeded: succeeded)
    }
}
