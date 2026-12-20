import Foundation
import XCTest
@testable import BarosCore

@MainActor
final class AppleHealthWorkoutReconcilerTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var recorder: FakeAppleHealthRecorder!
    private var source: FakeSnapshotSource!
    private var ledger: AppleHealthLedgerStore!
    private var outcomes: RecordingAppleHealthOutcomeReporter!
    private var sleeper: ManualSleeper!
    private var settingEnabled = true
    private var now = Date(timeIntervalSince1970: 1_800_000_060)
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let id = UUID()
    /// A confirmed copy with no recorded times or version.
    private let confirmedCopy = AppleHealthLedgerEntry.HealthCopy(
        writer: .thisDevice, syncVersion: nil, startedAt: nil, endedAt: nil, isSaveConfirmed: true
    )

    override func setUp() async throws {
        suiteName = "AppleHealthWorkoutReconcilerTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        recorder = FakeAppleHealthRecorder()
        source = FakeSnapshotSource()
        ledger = AppleHealthLedgerStore(defaults: defaults)
        outcomes = RecordingAppleHealthOutcomeReporter()
        sleeper = ManualSleeper()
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
            isSettingEnabled: { [unowned self] in settingEnabled },
            now: { [unowned self] in now },
            outcomeReporter: outcomes,
            sleep: { [unowned self] in await sleeper.sleep($0) }
        )
    }

    private func snapshot(_ status: AppleHealthWorkoutSnapshot.Status, endedAfter minutes: Double? = nil) -> AppleHealthWorkoutSnapshot {
        AppleHealthWorkoutSnapshot(
            workoutID: id,
            status: status,
            startedAt: start,
            endedAt: minutes.map { start.addingTimeInterval($0 * 60) },
            updatedAt: start.addingTimeInterval((minutes ?? 0) * 60),
            isDeleted: false,
            isVisible: true
        )
    }

    func testStartThenFinishSavesExactlyOneWorkout() async {
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.liveIDs, [id])
        XCTAssertEqual(ledger.entry(for: id)?.phase, .recording)

        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        now = start.addingTimeInterval(51 * 60)
        await reconciler.requestReconciliation().value
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.finishedIDs, [id])
        XCTAssertTrue(recorder.fallbackSaves.isEmpty)
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)
        XCTAssertEqual(ledger.entry(for: id)?.copy?.isSaveConfirmed,true)
        XCTAssertEqual(outcomes.recorded, [.saved(by: .iPhone, method: .liveSession, isConfirmed: true)], "Reported once")
    }

    func testOutcomesNameTheDeviceTheReconcilerRunsOn() async {
        // A Watch that records its own workouts runs the same reconciler: "this device" is the Watch.
        let reconciler = AppleHealthWorkoutReconciler(
            recorder: recorder,
            ledger: ledger,
            snapshotSource: source,
            isSettingEnabled: { true },
            now: { [unowned self] in now },
            outcomeReporter: outcomes,
            thisDevice: .watch
        )
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        await reconciler.requestReconciliation().value

        XCTAssertEqual(outcomes.recorded, [.saved(by: .watch, method: .liveSession, isConfirmed: true)])
    }

    func testDeleteConfirmationSaysWhatHappensToTheHealthCopy() {
        let reconciler = makeReconciler()
        XCTAssertEqual(reconciler.copyDeletion(for: id), .noCopy)

        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .recording(nil)))
        XCTAssertEqual(reconciler.copyDeletion(for: id), .noCopy, "Nothing saved yet")

        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .saved(confirmedCopy)))
        XCTAssertEqual(reconciler.copyDeletion(for: id), .deletesCopy)

        recorder.authorizationStatus = .denied
        XCTAssertEqual(reconciler.copyDeletion(for: id), .keepsCopyWithoutAccess)

        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .removedInHealth))
        XCTAssertEqual(reconciler.copyDeletion(for: id), .noCopy, "Already deleted in Health")
    }

    func testTransientFinishFailureFallsBackWithoutDuplicating() async {
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value

        // HealthKit saved the workout but reported a failure, so Baros never recorded the save.
        recorder.finishFailure = .transient
        recorder.finishSavesDespiteFailure = true
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .sessionLost)

        await reconciler.requestReconciliation().value

        XCTAssertTrue(recorder.fallbackSaves.isEmpty, "The existing copy must be found, not saved again")
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)
        XCTAssertEqual(outcomes.recorded, [.saved(by: .iPhone, method: .existingCopy, isConfirmed: true)])
    }

    func testNoPassRunsUntilASessionKeptAcrossARelaunchIsReattached() async {
        // Recording on this iPhone when the app quit. The workout finished meanwhile, and HealthKit kept the
        // session alive.
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .recording(.init(startedAt: start, syncVersion: 1))))
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        recorder.recoverableIDs = [id]
        let reconciler = makeReconciler()

        reconciler.recoverActiveSession()
        // A Watch message, a foreground or an edit asks for a pass before the session is back.
        let pass = reconciler.requestReconciliation()
        Task { recorder.finishRecovery() }
        await pass.value

        XCTAssertEqual(recorder.finishedIDs, [id], "The kept session saves, with the heart rate and energy it collected")
        XCTAssertTrue(recorder.fallbackSaves.isEmpty)
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)
    }

    func testTransientFinishFailureRetriesWithoutWaitingForAnotherEvent() async {
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value
        recorder.finishFailure = .transient
        recorder.saveFailure = .transient
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        await reconciler.requestReconciliation().value
        await waitUntilAsleep()
        XCTAssertEqual(sleeper.requested, [.seconds(30)])

        // The retry runs on its own, and failing again waits longer.
        sleeper.wakeAll()
        await waitUntilAsleep()
        XCTAssertEqual(recorder.saveAttempts, 1)
        XCTAssertEqual(sleeper.requested, [.seconds(30), .seconds(60)])

        recorder.saveFailure = nil
        await runRetryPass(reconciler)

        XCTAssertEqual(recorder.fallbackSaves, [id])
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)
        XCTAssertEqual(sleeper.requested.count, 2, "Nothing left to retry")
    }

    /// Waits, for a bounded time, until a timer has started.
    private func waitUntilAsleep() async {
        guard !sleeper.isAsleep else { return }
        let asleep = expectation(description: "A timer started")
        sleeper.onSleep = { asleep.fulfill() }
        await fulfillment(of: [asleep], timeout: 5)
        sleeper.onSleep = nil
    }

    /// Waits, for a bounded time, until `task` finishes, so a regression fails instead of hanging.
    private func finish(_ task: Task<Void, Never>) async {
        let finished = expectation(description: "The pass finished")
        Task {
            await task.value
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)
    }

    /// Wakes the scheduled retry and waits until its pass, not one the test asked for, has run.
    private func runRetryPass(_ reconciler: AppleHealthWorkoutReconciler) async {
        let lookedUp = expectation(description: "The retry pass looked the workout up")
        recorder.onLookup = { [unowned self] in
            recorder.onLookup = nil
            lookedUp.fulfill()
        }
        sleeper.wakeAll()
        await fulfillment(of: [lookedUp], timeout: 5)
        await reconciler.requestReconciliation().value
    }

    func testARetryLeftOverFromAFixedFailureDoesNotDelayTheNextOne() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .sessionLost(nil)))
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        recorder.saveFailure = .transient
        let reconciler = makeReconciler()
        await reconciler.requestReconciliation().value
        await waitUntilAsleep()

        // The next app event saves it before the timer fires.
        recorder.saveFailure = nil
        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)

        // Another workout's fallback then fails: it gets the first delay, not the old timer.
        let other = UUID()
        ledger.save(AppleHealthLedgerEntry(workoutID: other, state: .sessionLost(nil)))
        source.snapshots.append(AppleHealthWorkoutSnapshot(
            workoutID: other, status: .completed, startedAt: start, endedAt: start.addingTimeInterval(50 * 60),
            updatedAt: start.addingTimeInterval(50 * 60), isDeleted: false, isVisible: true
        ))
        recorder.saveFailure = .transient
        let retried = expectation(description: "A new retry timer started")
        sleeper.onSleep = { retried.fulfill() }
        await reconciler.requestReconciliation().value
        await fulfillment(of: [retried], timeout: 5)
        sleeper.onSleep = nil

        XCTAssertEqual(sleeper.requested, [.seconds(30), .seconds(30)])
    }

    func testAStoreReadFailingAfterTheLookupKeepsThePendingRetry() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .sessionLost(nil)))
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        recorder.saveFailure = .transient
        let reconciler = makeReconciler()
        await reconciler.requestReconciliation().value
        await waitUntilAsleep()

        // Another event's pass can't read the workout again after its lookup.
        recorder.saveFailure = nil
        recorder.onLookup = { [unowned self] in source.error = FakeSnapshotSource.Failure() }
        await reconciler.requestReconciliation().value
        source.error = nil

        await runRetryPass(reconciler)

        XCTAssertEqual(recorder.fallbackSaves, [id], "Saved by the retry, without another app event")
    }

    func testARetryThatCannotReadTheStoreKeepsRetrying() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .sessionLost(nil)))
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        recorder.saveFailure = .transient
        let reconciler = makeReconciler()
        await reconciler.requestReconciliation().value
        await waitUntilAsleep()

        // The retry's pass can't read the store.
        source.error = FakeSnapshotSource.Failure()
        sleeper.wakeAll()
        await waitUntilAsleep()
        XCTAssertEqual(sleeper.requested, [.seconds(30), .seconds(60)])

        source.error = nil
        recorder.saveFailure = nil
        await runRetryPass(reconciler)

        XCTAssertEqual(recorder.fallbackSaves, [id], "Saved by the retry, without another app event")
    }

    func testASessionHandedBackDuringTheFallbackLookupIsFinishedNotDiscarded() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .sessionLost(.init(startedAt: start, syncVersion: 1))))
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        // HealthKit returns the session kept across a relaunch after recovery timed out.
        recorder.onLookup = { [unowned self] in
            recorder.onLookup = nil
            recorder.liveIDs.insert(id)
        }
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value

        XCTAssertTrue(recorder.fallbackSaves.isEmpty)
        XCTAssertTrue(recorder.discardedIDs.isEmpty)
        XCTAssertEqual(recorder.finishedIDs, [id], "Saved with the heart rate and energy it collected")
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)
    }

    func testPassesGoAheadIfHealthKitNeverReturnsTheKeptSession() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .recording(.init(startedAt: start, syncVersion: 1))))
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        recorder.recoverableIDs = [id]
        let reconciler = makeReconciler()

        reconciler.recoverActiveSession()
        let pass = reconciler.requestReconciliation()
        await waitUntilAsleep()
        XCTAssertEqual(sleeper.requested, [.seconds(10)])
        sleeper.wakeAll()
        await finish(pass)
        XCTAssertEqual(recorder.fallbackSaves, [id], "Saved without the session")

        // HealthKit hands the session back late: it's ended, not saved a second time.
        let discarded = expectation(description: "The late session was discarded")
        recorder.onDiscard = { discarded.fulfill() }
        recorder.finishRecovery()
        await fulfillment(of: [discarded], timeout: 5)

        XCTAssertEqual(recorder.discardedIDs, [id])
        XCTAssertTrue(recorder.finishedIDs.isEmpty)
        XCTAssertEqual(recorder.fallbackSaves, [id])
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)
    }

    func testTurningTheSettingOffDuringAnotherWorkoutsFinishSavesNothingMore() async {
        // Two workouts recorded on this iPhone finish together; passes handle them in ID order.
        let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let second = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        for workoutID in [first, second] {
            ledger.save(AppleHealthLedgerEntry(workoutID: workoutID, state: .recording(.init(startedAt: start, syncVersion: 1))))
        }
        recorder.liveIDs = [first, second]
        source.snapshots = [first, second].map {
            AppleHealthWorkoutSnapshot(
                workoutID: $0, status: .completed, startedAt: start, endedAt: start.addingTimeInterval(50 * 60),
                updatedAt: start.addingTimeInterval(50 * 60), isDeleted: false, isVisible: true
            )
        }
        recorder.onFinish = { [unowned self] in settingEnabled = false }
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.finishedIDs, [first])
        XCTAssertEqual(recorder.discardedIDs, [second])
        XCTAssertEqual(ledger.entry(for: second)?.phase, .abandoned)
        XCTAssertEqual(outcomes.recorded, [.saved(by: .iPhone, method: .liveSession, isConfirmed: true), .abandoned(.writingOff)])
    }

    func testWorkoutDeletedDuringTheReplacementLookupIsNotReplaced() async {
        saveConfirmed()
        recorder.savedIDs = [id]
        source.snapshots = [completed(endedAfter: 65, updatedAfter: 120)]
        recorder.onLookup = { [unowned self] in
            source.snapshots = [completed(endedAfter: 65, updatedAfter: 130, isDeleted: true)]
        }
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value
        recorder.onLookup = nil
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.saveAttempts, 0, "No brief replace-then-delete")
        XCTAssertEqual(recorder.deletedIDs, [id])
        XCTAssertEqual(ledger.entry(for: id)?.phase, .deletedWithWorkout)
    }

    func testADeleteHeldUpByALateSessionRunsRightAfterItIsDiscarded() async {
        saveConfirmed()
        recorder.savedIDs = [id]
        recorder.liveIDs = [id]
        source.snapshots = [completed(endedAfter: 50, updatedAfter: 60, isDeleted: true)]
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.discardedIDs, [id])
        XCTAssertEqual(recorder.deletedIDs, [id], "Without waiting for another app event")
    }

    func testWorkoutDeletedDuringTheFallbackLookupIsNotSaved() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .sessionLost(nil)))
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        recorder.onLookup = { [unowned self] in
            source.snapshots = [completed(endedAfter: 50, updatedAfter: 60, isDeleted: true)]
        }
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value
        recorder.onLookup = nil
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.saveAttempts, 0, "No brief save-then-delete")
        XCTAssertTrue(recorder.deletedIDs.isEmpty)
        XCTAssertEqual(ledger.entry(for: id)?.phase, .abandoned)
        XCTAssertEqual(outcomes.recorded, [.abandoned(.workoutRemoved)])
    }

    func testTransientFallbackFailureRetriesOnTheNextPass() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .sessionLost(nil)))
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        recorder.saveFailure = .transient
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .sessionLost)

        recorder.saveFailure = nil
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.fallbackSaves.count, 1)
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)
        XCTAssertEqual(outcomes.recorded, [.saved(by: .iPhone, method: .fallback, isConfirmed: true)])
    }

    func testTerminalSaveFailureStopsRetrying() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .sessionLost(nil)))
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        recorder.saveFailure = .terminal
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .abandoned)
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.saveAttempts, 1)
        XCTAssertEqual(outcomes.recorded, [.abandoned(.healthKitRefused)])
    }

    func testFailedStartStillSavesWithTheFallbackAtFinish() async {
        recorder.startFailure = .transient
        source.snapshots = [snapshot(.active)]
        let reconciler = makeReconciler()
        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .sessionLost)

        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.fallbackSaves.count, 1)
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)
    }

    func testDiscardedWorkoutSavesNothing() async {
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value

        source.snapshots = [snapshot(.discarded)]
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.discardedIDs, [id])
        XCTAssertTrue(recorder.liveIDs.isEmpty)
        XCTAssertTrue(recorder.savedIDs.isEmpty)
        XCTAssertEqual(ledger.entry(for: id)?.phase, .abandoned)
        XCTAssertEqual(outcomes.recorded, [.abandoned(.workoutRemoved)])
    }

    func testFinishingWithTheSettingOffReportsWritingOff() async {
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value

        settingEnabled = false
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .abandoned)
        await reconciler.requestReconciliation().value

        XCTAssertEqual(outcomes.recorded, [.abandoned(.writingOff)], "Reported once")
    }

    func testAWorkoutWithTheSettingOffThroughoutReportsNothing() async {
        settingEnabled = false
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value

        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        await reconciler.requestReconciliation().value

        XCTAssertEqual(ledger.entry(for: id)?.phase, .abandoned)
        XCTAssertTrue(outcomes.recorded.isEmpty, "Health was never tried for it, so there is no outcome to report")
    }

    func testATerminalEntryIsKeptWhileItsWorkoutIsActiveAndForgottenOnceItEnds() async {
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value
        settingEnabled = false
        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .abandoned)

        settingEnabled = true
        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .abandoned, "Kept: without it, the fallback would save the workout")

        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        await reconciler.requestReconciliation().value
        await reconciler.requestReconciliation().value

        XCTAssertTrue(ledger.entries.isEmpty)
        XCTAssertTrue(AppleHealthLedgerStore(defaults: defaults).entries.isEmpty, "Forgotten on disk too")
        XCTAssertEqual(recorder.saveAttempts, 0)
        XCTAssertEqual(outcomes.recorded, [.abandoned(.writingOff)], "Reported once")
    }

    func testOnlyTheEntriesThatLinkACopyOutliveTheirWorkout() async {
        let removed = UUID(), abandonedAndGone = UUID(), savedAndGone = UUID()
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .saved(confirmedCopy)))
        ledger.save(AppleHealthLedgerEntry(workoutID: removed, state: .removedInHealth))
        ledger.save(AppleHealthLedgerEntry(workoutID: abandonedAndGone, state: .abandoned))
        ledger.save(AppleHealthLedgerEntry(workoutID: savedAndGone, state: .saved(confirmedCopy)))
        source.snapshots = [AppleHealthWorkoutSnapshot(
            workoutID: removed, status: .completed, startedAt: start, endedAt: start.addingTimeInterval(50 * 60),
            updatedAt: start, isDeleted: false, isVisible: true
        )]

        let reconciler = makeReconciler()
        await reconciler.requestReconciliation().value

        // A missing row never deletes a Health copy, and its link is kept in case the row comes back.
        XCTAssertEqual(Set(ledger.entries.keys), [id, savedAndGone])
    }

    func testFailedSnapshotFetchChangesNothing() async {
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value
        let before = ledger.entry(for: id)

        source.error = FakeSnapshotSource.Failure()
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.liveIDs, [id], "A failed fetch must not look like a missing row")
        XCTAssertTrue(recorder.discardedIDs.isEmpty)
        XCTAssertEqual(ledger.entry(for: id), before)
    }

    func testLocalDataResetDiscardsSessionsClearsTheLedgerAndKeepsSavedCopies() async {
        let saved = UUID()
        recorder.savedIDs = [saved]
        ledger.save(AppleHealthLedgerEntry(workoutID: saved, state: .saved(confirmedCopy)))
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value

        reconciler.prepareForLocalDataReset()
        XCTAssertTrue(ledger.entries.isEmpty)
        XCTAssertTrue(recorder.liveIDs.isEmpty, "Live sessions are discarded before any row is deleted")

        // Rows are gone after the reset. Passes while paused do nothing.
        source.snapshots = []
        await reconciler.requestReconciliation().value
        reconciler.resumeAfterLocalDataReset(succeeded: true)
        await reconciler.requestReconciliation().value

        XCTAssertTrue(recorder.liveIDs.isEmpty)
        XCTAssertEqual(recorder.savedIDs, [saved], "Saved Health copies stay after a reset")
        XCTAssertTrue(ledger.entries.isEmpty)
    }

    func testAFailedLocalDataResetKeepsTheLinksToSavedCopies() async {
        let saved = UUID()
        let savedEntry = AppleHealthLedgerEntry(workoutID: saved, state: .saved(confirmedCopy))
        ledger.save(savedEntry)
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value

        reconciler.prepareForLocalDataReset()
        reconciler.resumeAfterLocalDataReset(succeeded: false)

        XCTAssertEqual(ledger.entry(for: saved), savedEntry, "The workout stayed, so edits and deletes must still reach its copy")
        XCTAssertNotEqual(ledger.entry(for: id)?.phase, .recording, "Its session was discarded and isn't brought back")
    }

    func testFailedResetResumesAnInterruptedHealthDelete() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .deletingWithWorkout(confirmedCopy)))
        recorder.savedIDs = [id]
        source.snapshots = [completed(endedAfter: 50, updatedAfter: 100, isDeleted: true)]
        let reconciler = makeReconciler()

        reconciler.prepareForLocalDataReset()
        reconciler.resumeAfterLocalDataReset(succeeded: false)
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.deletedIDs, [id])
        XCTAssertEqual(ledger.entry(for: id)?.phase, .deletedWithWorkout)
    }

    func testFailedResetKeepsADeletedHealthCopyRestorable() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .deletedWithWorkout(confirmedCopy)))
        source.snapshots = [completed(endedAfter: 50, updatedAfter: 100, isDeleted: true)]
        let reconciler = makeReconciler()

        reconciler.prepareForLocalDataReset()
        reconciler.resumeAfterLocalDataReset(succeeded: false)
        await reconciler.requestReconciliation().value

        source.snapshots = [completed(endedAfter: 50, updatedAfter: 200)]
        await reconciler.requestReconciliation().value
        XCTAssertEqual(recorder.fallbackSaves, [id])
    }

    func testExistingCopyRecordsWhatHealthActuallyHolds() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .sessionLost(.init(startedAt: start, syncVersion: 1))))
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        let copy = AppleHealthSavedCopy(syncVersion: 9_999_999_999_999, startedAt: start, endedAt: start.addingTimeInterval(45 * 60))
        recorder.existingCopies[id] = copy
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value

        XCTAssertTrue(recorder.fallbackSaves.isEmpty)
        XCTAssertEqual(ledger.entry(for: id)?.lastWrittenVersion, copy.syncVersion)
        XCTAssertEqual(ledger.entry(for: id)?.copy?.endedAt,copy.endedAt)
    }

    func testSaveOnALockedPhoneIsSavedButNotConfirmed() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .sessionLost(nil)))
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        recorder.saveConfirmation = .savedWhileLocked
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value

        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)
        XCTAssertEqual(ledger.entry(for: id)?.copy?.isSaveConfirmed,false)
        XCTAssertEqual(outcomes.recorded, [.saved(by: .iPhone, method: .fallback, isConfirmed: false)])
    }

    func testTurningTheSettingOffDuringTheLookupStopsTheFallbackSave() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .sessionLost(nil)))
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        recorder.onLookup = { [unowned self] in settingEnabled = false }
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .abandoned)
        recorder.onLookup = nil
        settingEnabled = true
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.saveAttempts, 0, "Turning the setting back on later must not export it")
        XCTAssertEqual(outcomes.recorded, [.abandoned(.writingOff)])
    }

    func testResetDuringTheLookupStopsTheFallbackSave() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .sessionLost(nil)))
        source.snapshots = [snapshot(.completed, endedAfter: 50)]
        let reconciler = makeReconciler()
        recorder.onLookup = { reconciler.prepareForLocalDataReset() }

        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.saveAttempts, 0)
        XCTAssertTrue(ledger.entries.isEmpty)
    }

    private func completed(endedAfter minutes: Double, updatedAfter updated: Double, isDeleted: Bool = false) -> AppleHealthWorkoutSnapshot {
        AppleHealthWorkoutSnapshot(
            workoutID: id, status: .completed, startedAt: start,
            endedAt: start.addingTimeInterval(minutes * 60), updatedAt: start.addingTimeInterval(updated * 60),
            isDeleted: isDeleted, isVisible: true
        )
    }

    private func saveConfirmed(_ isConfirmed: Bool = true) {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .saved(AppleHealthLedgerEntry.HealthCopy(
            writer: .thisDevice, syncVersion: 1,
            startedAt: start, endedAt: start.addingTimeInterval(50 * 60), isSaveConfirmed: isConfirmed
        ))))
    }

    func testEditReplacesTheExistingCopy() async {
        saveConfirmed()
        recorder.savedIDs = [id]
        source.snapshots = [completed(endedAfter: 65, updatedAfter: 120)]
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.fallbackSaves, [id])
        XCTAssertEqual(ledger.entry(for: id)?.copy?.endedAt,start.addingTimeInterval(65 * 60))
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)
    }

    func testRefusedReplacementReachesTheSameCopyOnTheNextPass() async {
        saveConfirmed()
        recorder.savedIDs = [id]
        recorder.saveFailure = .terminal
        source.snapshots = [completed(endedAfter: 65, updatedAfter: 120)]
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value
        XCTAssertEqual(recorder.saveAttempts, 1)
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)

        recorder.saveFailure = nil
        await reconciler.requestReconciliation().value
        XCTAssertEqual(recorder.fallbackSaves, [id])
        XCTAssertEqual(ledger.entry(for: id)?.copy?.endedAt, start.addingTimeInterval(65 * 60))
    }

    func testRefusedDeleteChecksForTheCopyAgainOnTheNextPass() async {
        saveConfirmed()
        recorder.savedIDs = [id]
        recorder.deleteFailure = .terminal
        source.snapshots = [completed(endedAfter: 50, updatedAfter: 100, isDeleted: true)]
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)

        recorder.deleteFailure = nil
        await reconciler.requestReconciliation().value
        XCTAssertEqual(recorder.deletedIDs, [id])
    }

    func testRefusedDeleteAfterAnInterruptionKeepsThePendingDelete() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .deletingWithWorkout(confirmedCopy)))
        recorder.deleteFailure = .terminal
        source.snapshots = [completed(endedAfter: 50, updatedAfter: 100, isDeleted: true)]
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .deletingWithWorkout)

        recorder.deleteFailure = nil
        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .deletedWithWorkout)
    }

    func testHealthAccessRevokedDuringTheReplacementLookupKeepsTheCopyLinked() async {
        saveConfirmed()
        recorder.savedIDs = [id]
        source.snapshots = [completed(endedAfter: 65, updatedAfter: 120)]
        recorder.onLookup = { [unowned self] in
            recorder.authorizationStatus = .denied
            recorder.saveFailure = .terminal // HealthKit refuses a save without access.
        }
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.saveAttempts, 0)
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved, "Access given back later still reaches this copy")
    }

    func testHealthAccessRevokedDuringTheDeleteLookupKeepsTheCopyLinked() async {
        saveConfirmed()
        recorder.savedIDs = [id]
        source.snapshots = [completed(endedAfter: 50, updatedAfter: 60, isDeleted: true)]
        recorder.onLookup = { [unowned self] in
            recorder.authorizationStatus = .denied
            recorder.deleteFailure = .terminal // HealthKit refuses a delete without access.
        }
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value

        XCTAssertTrue(recorder.deletedIDs.isEmpty)
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved, "Access given back later still deletes this copy")
    }

    func testEditAfterTheCopyWasDeletedInHealthNeverRestoresIt() async {
        saveConfirmed()
        source.snapshots = [completed(endedAfter: 65, updatedAfter: 120)]
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .removedInHealth)
        source.snapshots = [completed(endedAfter: 70, updatedAfter: 130)]
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.saveAttempts, 0)
        XCTAssertNil(ledger.entry(for: id), "Settled, so forgotten: a finished workout without an entry isn't saved either")
    }

    func testEditOfACopySavedWhileLockedWaitsUntilItIsReadable() async {
        saveConfirmed(false)
        source.snapshots = [completed(endedAfter: 65, updatedAfter: 120)]
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)

        recorder.savedIDs = [id]
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.fallbackSaves, [id])
    }

    func testDeleteRemovesTheCopyAndARevertedDeleteSavesItAgain() async {
        saveConfirmed()
        recorder.savedIDs = [id]
        source.snapshots = [completed(endedAfter: 50, updatedAfter: 100, isDeleted: true)]
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value
        XCTAssertEqual(recorder.deletedIDs, [id])
        XCTAssertEqual(ledger.entry(for: id)?.phase, .deletedWithWorkout)

        source.snapshots = [completed(endedAfter: 50, updatedAfter: 200)]
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.fallbackSaves, [id])
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)
        XCTAssertEqual(outcomes.recorded, [.saved(by: .iPhone, method: .restored, isConfirmed: true)])
    }

    func testDeletingACopyAlreadyDeletedInHealthNeverRestoresIt() async {
        saveConfirmed()
        source.snapshots = [completed(endedAfter: 50, updatedAfter: 100, isDeleted: true)]
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .removedInHealth)

        source.snapshots = [completed(endedAfter: 50, updatedAfter: 200)]
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.saveAttempts, 0, "Reverting the delete must not recreate a copy the person deleted")
    }

    func testDeleteInterruptedByACrashIsStillTreatedAsABarosDelete() async {
        // HealthKit deleted the copy, but the app quit before recording it.
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .deletingWithWorkout(confirmedCopy)))
        source.snapshots = [completed(endedAfter: 50, updatedAfter: 100, isDeleted: true)]
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value
        XCTAssertEqual(ledger.entry(for: id)?.phase, .deletedWithWorkout)

        source.snapshots = [completed(endedAfter: 50, updatedAfter: 200)]
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.fallbackSaves, [id], "A reverted delete restores the copy Baros deleted")
    }

    func testRestoreDuringAnInterruptedDeleteKeepsOneCopy() async {
        // The delete failed after being recorded, then sync restored the workout.
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .deletingWithWorkout(confirmedCopy)))
        recorder.savedIDs = [id]
        source.snapshots = [completed(endedAfter: 50, updatedAfter: 200)]
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value

        XCTAssertTrue(recorder.deletedIDs.isEmpty, "The copy of a restored workout is never deleted")
        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved)
    }

    func testRestoredWorkoutWithNewTimesReplacesTheSurvivingCopy() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .deletingWithWorkout(confirmedCopy)))
        recorder.existingCopies[id] = AppleHealthSavedCopy(syncVersion: 5, startedAt: start, endedAt: start.addingTimeInterval(50 * 60))
        source.snapshots = [completed(endedAfter: 65, updatedAfter: 200)]
        let reconciler = makeReconciler()

        // The adopt pass asks for one more pass, which the drain loop runs before finishing.
        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.fallbackSaves, [id])
        XCTAssertEqual(ledger.entry(for: id)?.copy?.endedAt,start.addingTimeInterval(65 * 60))
        XCTAssertGreaterThan(ledger.entry(for: id)?.lastWrittenVersion ?? 0, 5)
    }

    func testTransientErrorWhileResumingAnInterruptedDeleteKeepsItsRecord() async {
        ledger.save(AppleHealthLedgerEntry(workoutID: id, state: .deletingWithWorkout(confirmedCopy)))
        recorder.deleteFailure = .transient
        source.snapshots = [completed(endedAfter: 50, updatedAfter: 100, isDeleted: true)]
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value

        XCTAssertEqual(ledger.entry(for: id)?.phase, .deletingWithWorkout)
    }

    func testRejectedDeleteIsRetriedFromScratch() async {
        saveConfirmed()
        recorder.savedIDs = [id]
        recorder.deleteFailure = .transient
        source.snapshots = [completed(endedAfter: 50, updatedAfter: 100, isDeleted: true)]
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value

        XCTAssertEqual(ledger.entry(for: id)?.phase, .saved, "HealthKit answered; this is not a crash")
    }

    func testReplacementThatAlreadyLandedIsAdoptedNotResaved() async {
        saveConfirmed()
        let landed = AppleHealthSavedCopy(syncVersion: 42, startedAt: start, endedAt: start.addingTimeInterval(65 * 60))
        recorder.existingCopies[id] = landed
        source.snapshots = [completed(endedAfter: 65, updatedAfter: 120)]
        let reconciler = makeReconciler()

        await reconciler.requestReconciliation().value

        XCTAssertEqual(recorder.saveAttempts, 0)
        XCTAssertEqual(ledger.entry(for: id)?.lastWrittenVersion, 42)
        XCTAssertEqual(ledger.entry(for: id)?.copy?.endedAt,landed.endedAt)
    }

    func testLedgerSurvivesRelaunch() async {
        let reconciler = makeReconciler()
        source.snapshots = [snapshot(.active)]
        await reconciler.requestReconciliation().value

        let reloaded = AppleHealthLedgerStore(defaults: defaults)

        XCTAssertEqual(reloaded.entry(for: id), ledger.entry(for: id))
    }

    func testCorruptLedgerLoadsEmpty() {
        defaults.set(Data("not json".utf8), forKey: AppleHealthLedgerStore.standardKey)

        XCTAssertTrue(AppleHealthLedgerStore(defaults: defaults).entries.isEmpty)
    }
}

@MainActor
private final class FakeSnapshotSource: AppleHealthWorkoutSnapshotSource {
    struct Failure: Error {}

    var snapshots: [AppleHealthWorkoutSnapshot] = []
    var error: Failure?

    func snapshots(includingWorkoutIDs workoutIDs: Set<UUID>) throws -> [AppleHealthWorkoutSnapshot] {
        if let error { throw error }
        return snapshots.filter { $0.status == .active || workoutIDs.contains($0.workoutID) }
    }
}

@MainActor
private final class FakeAppleHealthRecorder: AppleHealthWorkoutRecording {
    var authorizationStatus: AppleHealthAuthorization = .authorized
    var liveIDs: Set<UUID> = []
    var savedIDs: Set<UUID> = []
    var finishedIDs: [UUID] = []
    var discardedIDs: [UUID] = []
    var fallbackSaves: [UUID] = []
    var saveAttempts = 0
    var startFailure: AppleHealthRecordingFailure?
    var finishFailure: AppleHealthRecordingFailure?
    var finishSavesDespiteFailure = false
    var saveFailure: AppleHealthRecordingFailure?
    var saveConfirmation: AppleHealthSaveConfirmation = .visible
    var existingCopies: [UUID: AppleHealthSavedCopy] = [:]
    var onLookup: (() -> Void)?
    var onFinish: (() -> Void)?
    var onDiscard: (() -> Void)?

    func authorization() -> AppleHealthAuthorization { authorizationStatus }

    func liveSessionWorkoutIDs() -> Set<UUID> { liveIDs }

    /// Sessions HealthKit kept alive, reattached once `finishRecovery()` is called.
    var recoverableIDs: Set<UUID> = []
    private var isRecoveryFinished = false
    private var recoveryWaiter: CheckedContinuation<Void, Never>?

    func recoverActiveSession() async {
        if !isRecoveryFinished {
            await withCheckedContinuation { recoveryWaiter = $0 }
        }
        liveIDs.formUnion(recoverableIDs)
    }

    func finishRecovery() {
        isRecoveryFinished = true
        recoveryWaiter?.resume()
        recoveryWaiter = nil
    }

    func startSession(workoutID: UUID, startedAt: Date, syncVersion: Int64) async throws(AppleHealthRecordingFailure) {
        if let startFailure { throw startFailure }
        liveIDs.insert(workoutID)
    }

    func finishSession(workoutID: UUID, endedAt: Date) async throws(AppleHealthRecordingFailure) -> AppleHealthSaveConfirmation {
        // The session always ends after one attempt, even when the save fails.
        liveIDs.remove(workoutID)
        finishedIDs.append(workoutID)
        onFinish?()
        if let finishFailure {
            if finishSavesDespiteFailure { savedIDs.insert(workoutID) }
            throw finishFailure
        }
        savedIDs.insert(workoutID)
        return .visible
    }

    var deletedIDs: [UUID] = []
    var deleteFailure: AppleHealthRecordingFailure?

    func deleteSavedWorkout(workoutID: UUID) async throws(AppleHealthRecordingFailure) -> Int {
        if let deleteFailure { throw deleteFailure }
        let existed = savedIDs.contains(workoutID) || existingCopies[workoutID] != nil
        deletedIDs.append(workoutID)
        savedIDs.remove(workoutID)
        existingCopies[workoutID] = nil
        return existed ? 1 : 0
    }

    func discardSession(workoutID: UUID) {
        liveIDs.remove(workoutID)
        discardedIDs.append(workoutID)
        onDiscard?()
    }

    func savedWorkout(workoutID: UUID) async throws(AppleHealthRecordingFailure) -> AppleHealthSavedCopy? {
        onLookup?()
        if let copy = existingCopies[workoutID] { return copy }
        return savedIDs.contains(workoutID) ? AppleHealthSavedCopy(syncVersion: nil, startedAt: .distantPast, endedAt: .distantPast) : nil
    }

    func saveWorkout(
        workoutID: UUID,
        startedAt: Date,
        endedAt: Date,
        syncVersion: Int64
    ) async throws(AppleHealthRecordingFailure) -> AppleHealthSaveConfirmation {
        saveAttempts += 1
        if let saveFailure { throw saveFailure }
        fallbackSaves.append(workoutID)
        savedIDs.insert(workoutID)
        return saveConfirmation
    }
}

/// Stands in for the reconciler's timers: a sleep lasts until the test wakes it.
@MainActor
private final class ManualSleeper {
    private(set) var requested: [Duration] = []
    private var sleepers: [UUID: CheckedContinuation<Void, Never>] = [:]

    func sleep(_ duration: Duration) async {
        requested.append(duration)
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume() }
                sleepers[id] = continuation
                onSleep?()
            }
        } onCancel: {
            Task { @MainActor in self.wake(id) }
        }
    }

    private func wake(_ id: UUID) {
        sleepers.removeValue(forKey: id)?.resume()
    }

    var isAsleep: Bool { !sleepers.isEmpty }
    var onSleep: (() -> Void)?

    func wakeAll() {
        let sleepers = sleepers.values
        self.sleepers = [:]
        sleepers.forEach { $0.resume() }
    }
}
