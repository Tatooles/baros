import Foundation
import XCTest
@testable import BarosCore

/// The Watch writer rules from ADR 0005, "One writer per workout".
@MainActor
final class AppleHealthWatchWriterTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var recorder: WatchTestRecorder!
    private var watch: FakeWatchLink!
    private var source: WatchTestSnapshotSource!
    private var ledger: AppleHealthLedgerStore!
    private var outcomes: RecordingAppleHealthOutcomeReporter!
    private var settingEnabled = true
    private var now = Date(timeIntervalSince1970: 1_800_000_060)
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let id = UUID()

    override func setUp() async throws {
        suiteName = "AppleHealthWatchWriterTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        recorder = WatchTestRecorder()
        watch = FakeWatchLink()
        source = WatchTestSnapshotSource()
        ledger = AppleHealthLedgerStore(defaults: defaults)
        watch.ledger = ledger
        outcomes = RecordingAppleHealthOutcomeReporter()
        settingEnabled = true
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeReconciler() -> AppleHealthWorkoutReconciler {
        AppleHealthWorkoutReconciler(
            recorder: recorder,
            ledger: ledger,
            snapshotSource: source,
            watchLink: watch,
            isSettingEnabled: { [unowned self] in settingEnabled },
            now: { [unowned self] in now },
            outcomeReporter: outcomes
        )
    }

    private func snapshot(
        _ status: AppleHealthWorkoutSnapshot.Status,
        endedAfter minutes: Double? = nil,
        isVisible: Bool = true,
        isDeleted: Bool = false
    ) -> AppleHealthWorkoutSnapshot {
        AppleHealthWorkoutSnapshot(
            workoutID: id, status: status, startedAt: start,
            endedAt: minutes.map { start.addingTimeInterval($0 * 60) },
            updatedAt: start.addingTimeInterval((minutes ?? 0) * 60),
            isDeleted: isDeleted, isVisible: isVisible
        )
    }

    private func startOnWatch(_ reconciler: AppleHealthWorkoutReconciler) async {
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value
    }

    func testActivationAfterFirstObservationStillGivesTheWatchOneChance() async {
        watch.availability = .activating
        watch.holdsLaunch = true
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)
        XCTAssertTrue(watch.isLaunchHeld)
        XCTAssertNil(ledger.entry(for: id)?.writer)
        XCTAssertTrue(recorder.liveIDs.isEmpty)

        now.addTimeInterval(0.5)
        watch.availability = .available
        await reconciler.requestReconciliation().value
        watch.finishLaunch(.ready)
        XCTAssertEqual(watch.claims.count, 1)
        XCTAssertTrue(recorder.liveIDs.isEmpty)
        XCTAssertTrue(outcomes.recorded.isEmpty)
    }

    func testDefiniteUnavailabilityStartsOnPhoneAndNeverSwitchesWriters() async {
        watch.availability = .unavailable
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)
        XCTAssertEqual(recorder.liveIDs, [id])
        watch.availability = .available
        await reconciler.requestReconciliation().value
        XCTAssertTrue(watch.claims.isEmpty)
        XCTAssertEqual(outcomes.recorded, [.watchLaunchFellBack(.watchUnavailable)])
    }

    func testHidingTheOwnerDuringActivationCancelsBeforeChoosingAWriter() async {
        watch.availability = .activating
        watch.holdsLaunch = true
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)
        source.snapshots = [snapshot(.active, isVisible: false)]
        await reconciler.requestReconciliation().value
        XCTAssertEqual(watch.launchCancellations, 1)
        XCTAssertTrue(watch.claims.isEmpty)
        XCTAssertTrue(recorder.liveIDs.isEmpty)
    }

    /// A 50-minute workout the Watch recorded and saved.
    private func saveOnWatch(_ reconciler: AppleHealthWorkoutReconciler) async {
        await startOnWatch(reconciler)
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        await reconciler.requestReconciliation().value
        reconciler.handleWatchAcknowledgement(workoutID: id, token: watch.claims.first!.token, outcome: .saved)
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)
    }

    func testWatchIsRecordedAsTheWriterBeforeTheClaimIsSent() async {
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)

        XCTAssertEqual(watch.claims.count, 1)
        XCTAssertEqual(watch.writerWhenClaimWasSent, .pairedDevice(token: watch.claims.first!.token))
        XCTAssertTrue(recorder.liveIDs.isEmpty, "The iPhone never records a Watch-writer workout")
    }

    func testFinishSendsTheTokenAndOnlyTheAcknowledgementSavesIt() async throws {
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)
        let claim = try XCTUnwrap(watch.claims.first)
        XCTAssertEqual(claim.syncVersion, 1, "The first Watch copy needs a small, positive HealthKit version")

        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        await reconciler.requestReconciliation().value

        XCTAssertEqual(watch.commands, [.finish(workoutID: id, token: claim.token, endedAt: start.addingTimeInterval(50 * 60))])
        XCTAssertEqual(ledger.entry(for: id)?.phase, .awaitingPairedDevice)

        reconciler.handleWatchAcknowledgement(workoutID: id, token: claim.token, outcome: .saved)

        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)
        XCTAssertEqual(ledger.entry(for: id)?.copy?.syncVersion, claim.syncVersion)
        XCTAssertEqual(recorder.saveAttempts, 0, "Watch or nothing: the iPhone never saves it")
        XCTAssertEqual(outcomes.recorded, [.saved(by: .watch, method: .liveSession, isConfirmed: true)])
    }

    func testPendingCommandIsResentUntilAcknowledged() async {
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)
        source.snapshots = [snapshot(.completed, endedAfter: 50)]

        await reconciler.requestReconciliation().value
        await reconciler.requestReconciliation().value
        XCTAssertEqual(watch.commands.count, 2)

        reconciler.handleWatchAcknowledgement(workoutID: id, token: watch.claims.first!.token, outcome: .saved)
        await reconciler.requestReconciliation().value

        XCTAssertEqual(watch.commands.count, 2)
    }

    func testWatchNotReadyFallsBackToTheIPhone() async {
        watch.isReady = false
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)

        XCTAssertTrue(watch.claims.isEmpty)
        XCTAssertEqual(recorder.liveIDs, [id])
        XCTAssertEqual(ledger.entry(for: id)?.writer, .thisDevice)
        XCTAssertEqual(outcomes.recorded, [.watchLaunchFellBack(.timedOut)])
    }

    func testDiscardedWorkoutTellsTheWatchToDiscard() async {
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)

        source.snapshots = [snapshot(.discarded)]
        await reconciler.requestReconciliation().value
        reconciler.handleWatchAcknowledgement(workoutID: id, token: watch.claims.first!.token, outcome: .discarded)

        XCTAssertEqual(watch.commands, [.discard(workoutID: id, token: watch.claims.first!.token)])
        XCTAssertEqual(ledger.entry(for: id)?.phase, .abandoned)
        XCTAssertEqual(outcomes.recorded, [.watchAcknowledgementDiscarded])
    }

    func testWatchSetupFailureBeforeFinishReportsTheStageWithoutStartingASecondWriter() async throws {
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)
        let token = try XCTUnwrap(watch.claims.first?.token)

        reconciler.handleWatchAcknowledgement(workoutID: id, token: token, outcome: .failed, failure: .addMetadata)
        await reconciler.requestReconciliation().value

        XCTAssertEqual(outcomes.recorded, [.watchAcknowledgementFailed(.addMetadata)])
        XCTAssertEqual(ledger.entry(for: id)?.phase, .abandoned)
        XCTAssertTrue(recorder.liveIDs.isEmpty)
        XCTAssertEqual(watch.claims.count, 1)
    }

    func testAFailedFinishOnTheWatchAbandonsTheWorkout() async {
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        await reconciler.requestReconciliation().value

        reconciler.handleWatchAcknowledgement(workoutID: id, token: watch.claims.first!.token, outcome: .failed)
        reconciler.handleWatchAcknowledgement(workoutID: id, token: watch.claims.first!.token, outcome: .failed)

        XCTAssertEqual(ledger.entry(for: id)?.phase, .abandoned)
        XCTAssertEqual(outcomes.recorded, [.watchAcknowledgementFailed(.unknown)], "A duplicate acknowledgement isn't reported again")
    }

    func testHiddenOwnerDiscardsTheWatchSession() async {
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)

        source.snapshots = [snapshot(.active, isVisible: false)]
        await reconciler.requestReconciliation().value

        XCTAssertEqual(watch.commands, [.discard(workoutID: id, token: watch.claims.first!.token)])
    }

    func testSavedAcknowledgementWithoutAPendingFinishIsIgnored() async {
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)

        reconciler.handleWatchAcknowledgement(workoutID: id, token: watch.claims.first!.token, outcome: .saved)

        XCTAssertEqual(ledger.entry(for: id)?.phase, .recording)
    }

    func testStatusRequests() async {
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)

        let token = watch.claims.first!.token
        let stranger = UUID()
        XCTAssertEqual(reconciler.watchCommand(forStatusOf: stranger, token: token, isEndRequest: false),
                       .discard(workoutID: stranger, token: token))
        XCTAssertNil(reconciler.watchCommand(forStatusOf: id, token: token, isEndRequest: false), "After a relaunch, keep recording")
        XCTAssertEqual(reconciler.watchCommand(forStatusOf: id, token: token, isEndRequest: true), .discard(workoutID: id, token: token))
        XCTAssertEqual(ledger.entry(for: id)?.state, .awaitingPairedDevice(token: token, .discard))

        reconciler.handleWatchAcknowledgement(workoutID: id, token: token, outcome: .discarded)
        XCTAssertEqual(reconciler.watchCommand(forStatusOf: id, token: token, isEndRequest: false),
                       .discard(workoutID: id, token: token), "A claim already given up is never resumed")
        XCTAssertEqual(ledger.entry(for: id)?.state, .abandoned)
    }

    func testAcknowledgementForAnOldClaimIsIgnored() async {
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        await reconciler.requestReconciliation().value

        reconciler.handleWatchAcknowledgement(workoutID: id, token: UUID(), outcome: .discarded)

        XCTAssertEqual(ledger.entry(for: id)?.phase, .awaitingPairedDevice)
    }

    func testLocalDataResetTellsAWatchWriterToDiscard() async {
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)

        reconciler.prepareForLocalDataReset()

        XCTAssertEqual(watch.commands, [.discard(workoutID: id, token: watch.claims.first!.token)])
        XCTAssertTrue(ledger.entries.isEmpty)
    }

    func testDiscardingDuringTheWatchLaunchEndsTheLaunchAtOnce() async {
        watch.holdsLaunch = true
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value

        source.snapshots = [snapshot(.discarded)]
        await reconciler.requestReconciliation().value

        XCTAssertEqual(watch.launchCancellations, 1)
        XCTAssertTrue(recorder.liveIDs.isEmpty, "No iPhone session for a workout discarded during the launch")
        XCTAssertEqual(ledger.entry(for: id)?.phase, .abandoned)
        XCTAssertEqual(outcomes.recorded, [.watchLaunchFellBack(.workoutEnded), .abandoned(.workoutRemoved)])
    }

    func testFinishingDuringTheWatchLaunchSavesOnTheIPhone() async {
        watch.holdsLaunch = true
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value

        source.snapshots = [snapshot(.completed, endedAfter: 1)]
        await reconciler.requestReconciliation().value

        XCTAssertEqual(watch.launchCancellations, 1)
        XCTAssertTrue(recorder.liveIDs.isEmpty)
        XCTAssertEqual(recorder.saveAttempts, 1)
        XCTAssertEqual(ledger.entry(for: id)?.writer, .thisDevice)
        XCTAssertEqual(outcomes.recorded, [.watchLaunchFellBack(.workoutEnded), .saved(by: .iPhone, method: .fallback, isConfirmed: true)])
    }

    /// #553: the iPhone now waits longer for a slow Watch, so the wait mustn't hold up other Health work.
    func testASlowWatchLaunchDoesNotHoldUpOtherHealthWork() async {
        // Sorts after `id`, so the launch starts first in the pass.
        let editedID = UUID(uuidString: "FFFFFFFF-FFFF-4FFF-BFFF-FFFFFFFFFFFF")!
        let savedEnd = start.addingTimeInterval(-3600)
        ledger.save(AppleHealthLedgerEntry(workoutID: editedID, state: .saved(.init(
            writer: .thisDevice, syncVersion: 1, startedAt: start.addingTimeInterval(-7200), endedAt: savedEnd, isSaveConfirmed: true
        ))))
        recorder.savedCopy = AppleHealthSavedCopy(syncVersion: 1, startedAt: start.addingTimeInterval(-7200), endedAt: savedEnd)
        let edited = AppleHealthWorkoutSnapshot(
            workoutID: editedID, status: .completed, startedAt: start.addingTimeInterval(-7200),
            endedAt: savedEnd.addingTimeInterval(600), updatedAt: start, isDeleted: false, isVisible: true
        )
        watch.holdsLaunch = true
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active), edited]

        await reconciler.requestReconciliation().value

        XCTAssertTrue(watch.isLaunchHeld)
        XCTAssertEqual(recorder.saveAttempts, 1, "The edit reached Health while the Watch launch waited")
        XCTAssertEqual(ledger.entry(for: id)?.phase, .launchingPairedDevice)

        // Another pass while the launch still waits leaves the launching workout alone.
        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .launchingPairedDevice)

        // Another edit is in flight when the Watch answers. Claim before the save returns.
        recorder.onWrite = { [unowned self] in
            watch.finishLaunch(.ready)
            XCTAssertEqual(watch.claims.count, 1)
        }
        source.snapshots[1] = AppleHealthWorkoutSnapshot(
            workoutID: editedID, status: .completed, startedAt: edited.startedAt,
            endedAt: savedEnd.addingTimeInterval(900), updatedAt: start, isDeleted: false, isVisible: true
        )
        await reconciler.requestReconciliation().value

        XCTAssertEqual(watch.claims.count, 1)
        XCTAssertEqual(ledger.entry(for: id)?.writer, .pairedDevice(token: watch.claims.first!.token))
        XCTAssertTrue(recorder.liveIDs.isEmpty)
    }

    func testALaunchThatTimesOutWhileOtherPassesRunFallsBackToTheIPhone() async {
        watch.holdsLaunch = true
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value
        await reconciler.requestReconciliation().value

        watch.finishLaunch(.failed(.timedOut))
        await reconciler.requestReconciliation().value

        XCTAssertTrue(watch.claims.isEmpty)
        XCTAssertEqual(recorder.liveIDs, [id])
        XCTAssertEqual(ledger.entry(for: id)?.writer, .thisDevice)
        XCTAssertEqual(outcomes.recorded, [.watchLaunchFellBack(.timedOut)])
    }

    func testTurningOffHealthWhileWaitingCancelsBothWriters() async {
        watch.holdsLaunch = true
        let reconciler = makeReconciler()
        await startOnWatch(reconciler)
        settingEnabled = false
        await reconciler.requestReconciliation().value

        XCTAssertEqual(watch.launchCancellations, 1)
        XCTAssertTrue(watch.claims.isEmpty)
        XCTAssertTrue(recorder.liveIDs.isEmpty)
        XCTAssertEqual(ledger.entry(for: id)?.phase, .abandoned)
    }

    func testALocalDataResetDuringTheWatchLaunchEndsItAndClaimsNothing() async {
        watch.holdsLaunch = true
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value

        reconciler.prepareForLocalDataReset()
        XCTAssertEqual(watch.launchCancellations, 1, "The Watch session is told to end")
        source.snapshots = []
        reconciler.resumeAfterLocalDataReset(succeeded: true)
        await reconciler.requestReconciliation().value

        XCTAssertTrue(watch.claims.isEmpty)
        XCTAssertTrue(recorder.liveIDs.isEmpty)
        XCTAssertTrue(ledger.entries.isEmpty)
    }

    func testEditingAWatchSavedWorkoutReplacesItsHealthCopy() async throws {
        let reconciler = makeReconciler()
        await saveOnWatch(reconciler)
        let version = try XCTUnwrap(watch.claims.first?.syncVersion)
        recorder.savedCopy = AppleHealthSavedCopy(syncVersion: version, startedAt: start, endedAt: start.addingTimeInterval(50 * 60))
        source.snapshots = [snapshot(.completed, endedAfter: 65)]

        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.saveAttempts, 1)
        XCTAssertGreaterThan(try XCTUnwrap(ledger.entry(for: id)?.copy?.syncVersion), version)
        XCTAssertEqual(ledger.entry(for: id)?.copy?.endedAt, start.addingTimeInterval(65 * 60))
        XCTAssertEqual(watch.commands.count, 1, "Only the original finish; the iPhone edits the copy itself")
    }

    func testALateFailureForASavedWorkoutStillLetsEditsReachItsHealthCopy() async {
        let reconciler = makeReconciler()
        await saveOnWatch(reconciler)
        // A duplicate finish reached the Watch after it forgot this claim's outcome, so it answered `.failed`.
        reconciler.handleWatchAcknowledgement(workoutID: id, token: watch.claims.first!.token, outcome: .failed)
        recorder.savedCopy = AppleHealthSavedCopy(syncVersion: 1, startedAt: start, endedAt: start.addingTimeInterval(50 * 60))
        source.snapshots = [snapshot(.completed, endedAfter: 65)]

        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.saveAttempts, 1)
        XCTAssertEqual(ledger.entry(for: id)?.copy?.endedAt, start.addingTimeInterval(65 * 60))
    }

    func testDeletingAWatchSavedWorkoutDeletesItsHealthCopy() async {
        let reconciler = makeReconciler()
        await saveOnWatch(reconciler)
        recorder.savedCopy = AppleHealthSavedCopy(syncVersion: 1, startedAt: start, endedAt: start.addingTimeInterval(50 * 60))
        source.snapshots = [snapshot(.completed, endedAfter: 50, isDeleted: true)]

        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.deletedIDs, [id])
        XCTAssertEqual(ledger.entry(for: id)?.phase, .deletedWithWorkout)
    }

    func testAWatchCopyNotYetOnTheIPhoneIsDeletedOnceItArrives() async {
        let reconciler = makeReconciler()
        await saveOnWatch(reconciler)
        source.snapshots = [snapshot(.completed, endedAfter: 50, isDeleted: true)]

        // Health hasn't synced the Watch's copy to the iPhone yet: that isn't a delete in Health.
        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)
        XCTAssertTrue(recorder.deletedIDs.isEmpty)

        recorder.savedCopy = AppleHealthSavedCopy(syncVersion: 1, startedAt: start, endedAt: start.addingTimeInterval(50 * 60))
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.deletedIDs, [id])
        XCTAssertEqual(ledger.entry(for: id)?.phase, .deletedWithWorkout)
    }

    func testAWatchCopyThatNeverReachesTheIPhoneIsLookedForOnlyForTwoWeeks() async {
        let reconciler = makeReconciler()
        await saveOnWatch(reconciler)
        source.snapshots = [snapshot(.completed, endedAfter: 50, isDeleted: true)]

        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.copy?.missingSince, now, "The wait starts at the first miss")

        now = now.addingTimeInterval(13 * 24 * 60 * 60)
        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved, "Still waiting for Health to sync it")

        now = now.addingTimeInterval(2 * 24 * 60 * 60)
        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .removedInHealth)

        let lookups = recorder.lookups
        await reconciler.requestReconciliation().value
        XCTAssertEqual(recorder.lookups, lookups, "No lookup on every pass forever")
        XCTAssertTrue(recorder.deletedIDs.isEmpty)
    }

    func testAnUnconfirmedCopyFoundDuringTheWaitIsConfirmed() async {
        let reconciler = makeReconciler()
        await saveOnWatch(reconciler)
        source.snapshots = [snapshot(.completed, endedAfter: 65)]
        await reconciler.requestReconciliation().value
        XCTAssertNotNil(ledger.entry(for: id)?.copy?.missingSince)

        recorder.savedCopy = AppleHealthSavedCopy(syncVersion: 1, startedAt: start, endedAt: start.addingTimeInterval(50 * 60))
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.saveAttempts, 1, "The edit replaced it")
        XCTAssertNil(ledger.entry(for: id)?.copy?.missingSince)
        XCTAssertEqual(ledger.entry(for: id)?.copy?.isSaveConfirmed, true)
    }

    func testAnEditMadeWhileWaitingOnTheWatchReachesTheHealthCopyWhenItSaves() async {
        let reconciler = makeReconciler()
        await finishOnWatchThenChange(reconciler, to: snapshot(.completed, endedAfter: 65))
        let replaced = expectation(description: "The edit replaces the Watch's copy")
        recorder.onWrite = { replaced.fulfill() }

        // Nothing else changes after the acknowledgement: it must start the pass itself.
        reconciler.handleWatchAcknowledgement(workoutID: id, token: watch.claims.first!.token, outcome: .saved)
        await fulfillment(of: [replaced], timeout: 1)
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.saveAttempts, 1)
        XCTAssertEqual(ledger.entry(for: id)?.copy?.endedAt, start.addingTimeInterval(65 * 60))
    }

    func testADeleteMadeWhileWaitingOnTheWatchReachesTheHealthCopyWhenItSaves() async {
        let reconciler = makeReconciler()
        await finishOnWatchThenChange(reconciler, to: snapshot(.completed, endedAfter: 50, isDeleted: true))
        let deleted = expectation(description: "The delete removes the Watch's copy")
        recorder.onWrite = { deleted.fulfill() }

        reconciler.handleWatchAcknowledgement(workoutID: id, token: watch.claims.first!.token, outcome: .saved)
        await fulfillment(of: [deleted], timeout: 1)
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.deletedIDs, [id])
        XCTAssertEqual(ledger.entry(for: id)?.phase, .deletedWithWorkout)
    }

    /// Finishes a 50-minute Watch workout, then applies `change` while the finish waits on the Watch.
    /// The Watch's copy has already reached this iPhone's Health store when it acknowledges.
    private func finishOnWatchThenChange(_ reconciler: AppleHealthWorkoutReconciler, to change: AppleHealthWorkoutSnapshot) async {
        await startOnWatch(reconciler)
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        await reconciler.requestReconciliation().value
        source.snapshots = [change]
        await reconciler.requestReconciliation().value
        recorder.savedCopy = AppleHealthSavedCopy(syncVersion: 1, startedAt: start, endedAt: start.addingTimeInterval(50 * 60))
        XCTAssertEqual(recorder.saveAttempts + recorder.deletedIDs.count, 0, "Nothing reaches Health before the acknowledgement")
    }
}

@MainActor
private final class FakeWatchLink: AppleHealthWatchLinking {
    weak var ledger: AppleHealthLedgerStore?
    var availability = AppleHealthWatchAvailability.available
    var isReady = true
    var claims: [(workoutID: UUID, token: UUID, syncVersion: Int64)] = []
    var writerWhenClaimWasSent: AppleHealthLedgerEntry.Writer?
    var commands: [AppleHealthWatchCommand] = []

    /// When set, a launch waits until `cancelLaunch`, like a Watch that never answers.
    var holdsLaunch = false
    var launchCancellations = 0
    private var heldLaunch: (@MainActor (AppleHealthWatchLaunchResult) -> Void)?

    func prepareWatchSession(_ completion: @escaping @MainActor (AppleHealthWatchLaunchResult) -> Void) {
        heldLaunch = completion
        if !holdsLaunch { finishLaunch(isReady ? .ready : .failed(.timedOut)) }
    }

    func cancelLaunch() {
        launchCancellations += 1
        finishLaunch(.failed(.workoutEnded))
    }

    var isLaunchHeld: Bool { heldLaunch != nil }

    /// Ends a held launch, like a Watch that answers late or a launch that times out.
    func finishLaunch(_ result: AppleHealthWatchLaunchResult) {
        let completion = heldLaunch
        heldLaunch = nil
        completion?(result)
    }

    func sendClaim(workoutID: UUID, startedAt: Date, token: UUID, syncVersion: Int64) {
        writerWhenClaimWasSent = ledger?.entry(for: workoutID)?.writer
        claims.append((workoutID, token, syncVersion))
    }

    func send(_ command: AppleHealthWatchCommand) {
        commands.append(command)
    }
}

@MainActor
private final class WatchTestSnapshotSource: AppleHealthWorkoutSnapshotSource {
    var snapshots: [AppleHealthWorkoutSnapshot] = []

    func snapshots(includingWorkoutIDs workoutIDs: Set<UUID>) throws -> [AppleHealthWorkoutSnapshot] {
        snapshots.filter { $0.status == .active || workoutIDs.contains($0.workoutID) }
    }
}

@MainActor
private final class WatchTestRecorder: AppleHealthWorkoutRecording {
    var liveIDs: Set<UUID> = []
    var saveAttempts = 0
    var savedCopy: AppleHealthSavedCopy?
    var deletedIDs: [UUID] = []
    var lookups = 0
    /// Called after each save or delete reaches Health.
    var onWrite: (() -> Void)?

    func authorization() -> AppleHealthAuthorization { .authorized }
    func liveSessionWorkoutIDs() -> Set<UUID> { liveIDs }
    func recoverActiveSession() async {}
    func startSession(workoutID: UUID, startedAt: Date, syncVersion: Int64) async throws(AppleHealthRecordingFailure) {
        liveIDs.insert(workoutID)
    }
    func finishSession(workoutID: UUID, endedAt: Date) async throws(AppleHealthRecordingFailure) -> AppleHealthSaveConfirmation {
        liveIDs.remove(workoutID)
        return .visible
    }
    func discardSession(workoutID: UUID) { liveIDs.remove(workoutID) }
    func savedWorkout(workoutID: UUID) async throws(AppleHealthRecordingFailure) -> AppleHealthSavedCopy? {
        lookups += 1
        return savedCopy
    }
    func saveWorkout(
        workoutID: UUID, startedAt: Date, endedAt: Date, syncVersion: Int64
    ) async throws(AppleHealthRecordingFailure) -> AppleHealthSaveConfirmation {
        saveAttempts += 1
        onWrite?()
        return .visible
    }
    func deleteSavedWorkout(workoutID: UUID) async throws(AppleHealthRecordingFailure) -> Int {
        guard savedCopy != nil else { return 0 }
        savedCopy = nil
        deletedIDs.append(workoutID)
        onWrite?()
        return 1
    }
}
