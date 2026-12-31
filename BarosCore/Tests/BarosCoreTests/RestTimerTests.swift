import SwiftData
import XCTest
@testable import BarosCore

@MainActor
final class RestTimerTests: XCTestCase {
    private final class Notifications: RestNotificationScheduling {
        var scheduled: [WorkoutRest] = []
        var authorizationRequests: [Bool] = []
        var removals = 0
        func schedule(_ rest: WorkoutRest, requestAuthorization: Bool) {
            scheduled.append(rest)
            authorizationRequests.append(requestAuthorization)
        }
        func remove() { removals += 1 }
    }

    @MainActor
    private final class Harness {
        var now = Date(timeIntervalSince1970: 1000)
        var persisted: WorkoutRest?
        var alerts = 0
        var voiceOverRunning = false
        let notifications = Notifications()
        lazy var timer = RestTimerCoordinator(
            clock: { [unowned self] in self.now },
            persist: { [unowned self] in self.persisted = $0 }, notifications: notifications,
            foregroundAlert: { [unowned self] in self.alerts += 1 },
            voiceOverRunning: { [unowned self] in self.voiceOverRunning }, schedulesTasks: false)
    }

    func testStartReplaceAndIgnoreStaleVisibilityIncludingSameSet() throws {
        let h = Harness()
        let session = UUID()
        let first = UUID()
        let second = UUID()
        let firstSlot = h.timer.slot(for: first)
        let secondSlot = h.timer.slot(for: second)
        h.timer.start(sessionID: session, setID: first, duration: 90)
        let old = try XCTUnwrap(h.timer.current)
        XCTAssertNil(h.timer.headerPeriod)
        XCTAssertEqual(old.rest.remainingSeconds(at: h.now), 90)
        h.timer.reportInlineVisibility(false, restID: old.rest.id)
        XCTAssertTrue(h.timer.headerPeriod === old)
        h.timer.start(sessionID: session, setID: second, duration: 120)
        let replacement = try XCTUnwrap(h.timer.current)
        XCTAssertNil(firstSlot.period)
        XCTAssertTrue(secondSlot.period === replacement)
        XCTAssertNil(h.timer.headerPeriod)
        h.timer.reportInlineVisibility(false, restID: old.rest.id)
        XCTAssertNil(h.timer.inlineIsVisible)
        h.timer.reportInlineVisibility(true, restID: replacement.rest.id)
        XCTAssertNil(h.timer.headerPeriod)
        h.timer.start(sessionID: session, setID: second, duration: 120)
        h.timer.reportInlineVisibility(false, restID: replacement.rest.id)
        XCTAssertNil(h.timer.inlineIsVisible)
        XCTAssertEqual(h.notifications.authorizationRequests, [true, true, true])
    }

    func testWatchUsesCurrentWorkoutRestDatesAndClearsOnSkipUndoOrDisable() {
        let h = Harness()
        let session = UUID()
        let set = UUID()
        func snapshot() -> WatchRestSnapshot {
            WatchRestSnapshot(workoutID: session, period: h.timer.current)
        }
        let clear = snapshot()
        h.timer.start(sessionID: session, setID: set, duration: 90)
        XCTAssertNil(WatchRestSnapshot(workoutID: UUID(), period: h.timer.current).interval)
        h.now.addTimeInterval(10)
        h.timer.adjust(by: 15)
        XCTAssertEqual(snapshot().countdown(at: h.now)?.seconds, 95)
        h.timer.skip()
        XCTAssertEqual(snapshot(), clear)
        h.timer.start(sessionID: session, setID: set, duration: 60)
        h.timer.cancel(ifStartedBy: set)
        XCTAssertEqual(snapshot(), clear)
        h.timer.start(sessionID: session, setID: set, duration: 60)
        h.timer.setEnabled(false)
        XCTAssertEqual(snapshot(), clear)
    }

    func testAdjustFloorSkipAndNoAlert() throws {
        let h = Harness()
        h.timer.start(sessionID: UUID(), setID: UUID(), duration: 90)
        let rest = try XCTUnwrap(h.timer.current?.rest)
        h.timer.adjust(by: 15)
        XCTAssertEqual(h.timer.current?.rest.endsAt, rest.endsAt.addingTimeInterval(15))
        h.now = rest.endsAt.addingTimeInterval(-5)
        h.timer.adjust(by: -300)
        XCTAssertEqual(h.timer.current?.rest.endsAt, h.now.addingTimeInterval(1))
        XCTAssertEqual(h.notifications.scheduled.count, 3)
        XCTAssertEqual(h.notifications.authorizationRequests, [true, false, false])
        h.timer.skip()
        XCTAssertNil(h.timer.current)
        XCTAssertEqual(h.persisted?.wasSkipped, true)
        XCTAssertEqual(h.notifications.removals, 1)
        h.timer.setScenePhase(.background)
        h.now = h.now.addingTimeInterval(200)
        h.timer.setScenePhase(.foreground)
        XCTAssertNil(h.timer.slot(for: rest.setID).period)
        XCTAssertEqual(h.alerts, 0)
    }

    func testUndoSkipKeepsTheAdjustedDeadlineAndTheCompletedSet() throws {
        let h = Harness()
        let (context, engine, session, exercise) = try fixture(timer: h.timer)
        let set = exercise.sortedSets[0]
        try engine.toggleSetCompletion(set, context: context)
        h.timer.adjust(by: 15)
        let rest = try XCTUnwrap(h.timer.current?.rest)
        h.timer.skip()
        h.timer.reconcile(with: session)
        XCTAssertNil(h.timer.current)
        XCTAssertTrue(set.isCompleted)
        let slot = h.timer.slot(for: set.id)
        XCTAssertEqual(slot.period?.rest.wasSkipped, true)
        h.timer.reportInlineVisibility(false, restID: rest.id)
        XCTAssertEqual(h.timer.headerPeriod?.rest.wasSkipped, true)

        h.now.addTimeInterval(3)
        h.timer.undoSkip(restID: rest.id)
        XCTAssertEqual(h.timer.current?.rest, rest)
        XCTAssertEqual(h.timer.current?.rest.remainingSeconds(at: h.now), 102)
        XCTAssertEqual(h.persisted, rest)
        XCTAssertTrue(set.isCompleted)
        XCTAssertEqual(h.notifications.scheduled.last, rest)
        XCTAssertEqual(h.notifications.authorizationRequests, [true, false, false])
        XCTAssertEqual(WatchRestSnapshot(workoutID: session.id, period: h.timer.current)
            .countdown(at: h.now)?.seconds, 102)
        h.timer.undoSkip(restID: rest.id)
        XCTAssertEqual(h.notifications.scheduled.count, 3)
        h.now = rest.endsAt
        h.timer.expireIfNeeded()
        XCTAssertEqual(h.alerts, 1)
    }

    func testUndoWindowIsLongerWithVoiceOverAndNeverOutlastsRest() throws {
        for (duration, voiceOver, window) in [(90, false, 4.0), (90, true, 10.0), (2, false, 2.0), (2, true, 2.0)] {
            let h = Harness()
            h.voiceOverRunning = voiceOver
            let set = UUID()
            h.timer.start(sessionID: UUID(), setID: set, duration: duration)
            let rest = try XCTUnwrap(h.timer.current?.rest)
            let slot = h.timer.slot(for: set)
            h.timer.skip()
            h.now.addTimeInterval(window - 0.1)
            h.timer.expireIfNeeded()
            XCTAssertEqual(slot.period?.rest.wasSkipped, true)
            h.now = rest.startedAt.addingTimeInterval(window)
            h.timer.undoSkip(restID: rest.id)
            XCTAssertNil(h.timer.current)
            XCTAssertNil(slot.period)
            XCTAssertEqual(h.notifications.scheduled.count, 1)
            XCTAssertEqual(h.alerts, 0)
        }
    }

    func testReplacementOrUncheckingTheSetInvalidatesUndo() throws {
        let h = Harness()
        let (context, engine, session, exercise) = try fixture(timer: h.timer)
        let first = exercise.sortedSets[0]
        let second = try engine.addSet(to: exercise, context: context)
        try engine.toggleSetCompletion(first, context: context)
        let old = try XCTUnwrap(h.timer.current?.rest)
        h.timer.skip()
        try engine.toggleSetCompletion(second, context: context)
        let latest = try XCTUnwrap(h.timer.current?.rest)
        h.timer.skip()
        h.timer.undoSkip(restID: old.id)
        XCTAssertNil(h.timer.current)
        XCTAssertNil(h.timer.slot(for: first.id).period)
        XCTAssertEqual(h.timer.slot(for: second.id).period?.rest.id, latest.id)
        try engine.toggleSetCompletion(second, context: context)
        h.timer.reconcile(with: session)
        h.timer.undoSkip(restID: latest.id)
        XCTAssertNil(h.timer.current)
        XCTAssertNil(h.timer.slot(for: second.id).period)
        XCTAssertNil(h.persisted)
        XCTAssertTrue(first.isCompleted)
    }

    func testExpiryOnlyAlertsOnceInForegroundAndClearsPersistedState() throws {
        let h = Harness()
        h.timer.start(sessionID: UUID(), setID: UUID(), duration: 90)
        h.now = h.now.addingTimeInterval(90)
        h.timer.expireIfNeeded()
        XCTAssertEqual(h.timer.current?.isFinished, true)
        XCTAssertNil(h.persisted)
        XCTAssertEqual(h.alerts, 1)
        XCTAssertEqual(h.notifications.removals, 1)
        h.timer.expireIfNeeded()
        XCTAssertEqual(h.alerts, 1)
    }

    func testBackgroundExpiryDoesNotReplayAndClearsDeliveredAlertOnReturn() {
        for taskFiresFirst in [false, true] {
            let h = Harness()
            h.timer.start(sessionID: UUID(), setID: UUID(), duration: 90)
            h.timer.setScenePhase(.background)
            h.now = h.now.addingTimeInterval(95)
            if taskFiresFirst { h.timer.expireIfNeeded() }
            XCTAssertEqual(h.notifications.removals, 0)
            h.timer.setScenePhase(.foreground)
            XCTAssertEqual(h.alerts, 0)
            XCTAssertEqual(h.notifications.removals, 1)
            XCTAssertNil(h.timer.current)
            XCTAssertNil(h.persisted)
            h.timer.setScenePhase(.background)
            h.timer.setScenePhase(.foreground)
            XCTAssertEqual(h.notifications.removals, 1)
        }
    }

    func testReturningBeforeExpiryKeepsPendingAlert() {
        let h = Harness()
        h.timer.start(sessionID: UUID(), setID: UUID(), duration: 90)
        h.timer.setScenePhase(.background)
        h.now = h.now.addingTimeInterval(30)
        h.timer.setScenePhase(.foreground)
        XCTAssertEqual(h.notifications.removals, 0)
        XCTAssertEqual(h.timer.current?.isFinished, false)
        h.now = h.now.addingTimeInterval(60)
        h.timer.expireIfNeeded()
        XCTAssertEqual(h.alerts, 1)
        XCTAssertEqual(h.notifications.removals, 1)
    }

    func testOnlyPresentedAndShownSlotsStayRetained() throws {
        let h = Harness()
        let shown = UUID()
        let shownSlot = h.timer.slot(for: shown)
        weak var released: RestTimerSlot?
        do {
            let transient = h.timer.slot(for: UUID())
            released = transient
        }
        XCTAssertNil(released)
        let unshown = UUID()
        h.timer.start(sessionID: UUID(), setID: unshown, duration: 90)
        let period = try XCTUnwrap(h.timer.current)
        XCTAssertTrue(h.timer.slot(for: unshown).period === period)
        XCTAssertEqual(h.timer.liveSlotCount, 2)
        XCTAssertTrue(h.timer.slot(for: shown) === shownSlot)
        h.timer.cancel()
        XCTAssertNil(h.timer.slot(for: unshown).period)
        h.timer.start(sessionID: UUID(), setID: shown, duration: 90)
        XCTAssertTrue(shownSlot.period === h.timer.current)
        XCTAssertEqual(h.timer.liveSlotCount, 1)
    }

    func testOnlyHeaderControlsAutoCloseAndStayOpenForVoiceOver() throws {
        for voiceOver in [false, true] {
            let timer = RestTimerCoordinator(voiceOverRunning: { voiceOver })
            timer.start(sessionID: UUID(), setID: UUID(), duration: 90)
            XCTAssertFalse(timer.isCollapseScheduled)
            let rest = try XCTUnwrap(timer.current?.rest)
            timer.reportInlineVisibility(false, restID: rest.id)
            timer.toggleControls()
            XCTAssertEqual(timer.headerPeriod?.controlsExpanded, true)
            XCTAssertEqual(timer.isCollapseScheduled, !voiceOver)
            timer.adjust(by: 15)
            XCTAssertEqual(timer.isCollapseScheduled, !voiceOver)
            timer.reportInlineVisibility(true, restID: rest.id)
            XCTAssertFalse(timer.isCollapseScheduled)
            timer.cancel()
        }
    }

    func testRestoreUnexpiredAndRejectExpiredSkippedOrInvisibleWorkout() throws {
        let h = Harness()
        let (context, engine, session, exercise) = try fixture(timer: h.timer)
        let set = exercise.sortedSets[0]
        try engine.toggleSetCompletion(set, context: context)
        let rest = try XCTUnwrap(h.persisted)
        let restore = RestTimerCoordinator(
            restoredRest: rest, clock: { h.now }, notifications: h.notifications, schedulesTasks: false)
        restore.reconcile(with: session)
        XCTAssertEqual(restore.current?.rest, rest)
        XCTAssertEqual(restore.current?.controlsExpanded, false)
        XCTAssertNotNil(restore.headerPeriod, "A collapsed exercise has no row to report that it's hidden")
        restore.reportInlineVisibility(true, restID: rest.id)
        XCTAssertNil(restore.headerPeriod)
        XCTAssertEqual(h.notifications.authorizationRequests.last, false)
        restore.reconcile(with: nil)
        XCTAssertNil(restore.current)
        XCTAssertEqual(h.notifications.removals, 1)
        var skipped = rest
        skipped.wasSkipped = true
        let skippedRestore = RestTimerCoordinator(restoredRest: skipped, clock: { h.now }, schedulesTasks: false)
        skippedRestore.reconcile(with: session)
        XCTAssertNil(skippedRestore.current)
        h.now = rest.endsAt.addingTimeInterval(1)
        let expired = RestTimerCoordinator(
            restoredRest: rest, clock: { h.now },
            foregroundAlert: { XCTFail("Expired rest must not replay") }, schedulesTasks: false)
        expired.reconcile(with: session)
        XCTAssertNil(expired.current)
    }

    func testCompletionRPEEditingUncompleteDeleteAndSaveFailureIntegration() throws {
        let h = Harness()
        let (context, engine, session, exercise) = try fixture(timer: h.timer)
        let first = exercise.sortedSets[0]
        let second = try engine.addSet(to: exercise, context: context)
        try engine.toggleSetCompletion(first, context: context)
        let firstRest = try XCTUnwrap(h.timer.current?.rest)
        XCTAssertEqual(firstRest.sessionID, session.id)
        try engine.commitActiveSetDraft(first, values: .init(weight: 100, reps: 6), context: context)
        try engine.applyActiveSetRPESelection(
            first, rpe: 8, preparedValues: .init(weight: 100, reps: 6), context: context)
        XCTAssertEqual(h.timer.current?.rest, firstRest)
        try engine.applyActiveSetRPESelection(
            second, rpe: 9, preparedValues: .init(weight: 100, reps: 5), context: context)
        XCTAssertEqual(h.timer.current?.rest.setID, second.id)
        try engine.toggleSetCompletion(first, context: context)
        XCTAssertEqual(h.timer.current?.rest.setID, second.id)
        try engine.toggleSetCompletion(second, context: context)
        XCTAssertNil(h.timer.current)
        enum SaveFailure: Error { case expected }
        XCTAssertThrowsError(
            try engine.toggleSetCompletion(first, context: context, save: { _ in throw SaveFailure.expected }))
        XCTAssertNil(h.timer.current)
        try engine.retrySetSave(in: session, context: context)
        XCTAssertEqual(h.timer.current?.rest.setID, first.id)
        try engine.removeSet(first, context: context)
        XCTAssertNil(h.timer.current)
        XCTAssertEqual(h.alerts, 0)
    }

    func testFinishDiscardAndRemovingExerciseCancelRest() throws {
        for operation in 0..<3 {
            let h = Harness()
            let (context, engine, session, exercise) = try fixture(timer: h.timer)
            try engine.toggleSetCompletion(exercise.sortedSets[0], context: context)
            switch operation {
            case 0: try engine.finishWorkout(session, context: context)
            case 1: try engine.discardWorkout(session, context: context)
            default: try engine.removeLoggedExercise(exercise, context: context)
            }
            XCTAssertNil(h.timer.current)
            XCTAssertNil(h.persisted)
            XCTAssertEqual(h.notifications.removals, 1)
            XCTAssertEqual(h.alerts, 0)
        }
    }

    func testOwnedRestWaitsForInitialOwnerResolutionAndCancelsAfterConfirmedSignOut() throws {
        let h = Harness()
        let (context, engine, session, exercise) = try fixture(timer: h.timer)
        session.syncOwnerTokenIdentifier = "owner-a"
        try engine.toggleSetCompletion(exercise.sortedSets[0], context: context)
        let rest = try XCTUnwrap(h.persisted)
        let restored = RestTimerCoordinator(
            restoredRest: rest, clock: { h.now }, notifications: h.notifications,
            schedulesTasks: false)
        restored.reconcile(with: nil, ownerState: .resolving(ownerTokenIdentifier: nil))
        XCTAssertEqual(restored.restForReconciliation, rest)
        XCTAssertEqual(h.notifications.removals, 0)
        let unrelated = WorkoutSession(title: "Unclaimed", startedAt: h.now, status: .active, source: .blank)
        restored.reconcile(with: unrelated, ownerState: .resolving(ownerTokenIdentifier: nil))
        XCTAssertEqual(restored.restForReconciliation, rest)
        XCTAssertEqual(h.notifications.removals, 0)
        restored.reconcile(with: session, ownerState: .active(ownerTokenIdentifier: "owner-a"))
        XCTAssertEqual(restored.current?.rest, rest)
        restored.reconcile(with: nil, ownerState: .localOnly)
        XCTAssertNil(restored.restForReconciliation)
        XCTAssertEqual(h.notifications.removals, 1)
    }

    func testCompletionUsesCurrentOwnerSettingsForVisibleUnclaimedWorkout() throws {
        let h = Harness()
        let (context, engine, _, exercise) = try fixture(timer: h.timer)
        let settings = UserSettings(defaultRestTimerSeconds: 120, syncOwnerTokenIdentifier: "owner-a")
        context.insert(settings)
        engine.restSettingsOwnerTokenIdentifier = "owner-a"
        try engine.toggleSetCompletion(exercise.sortedSets[0], context: context)
        XCTAssertEqual(h.timer.current?.rest.remainingSeconds(at: h.now), 120)
    }

    func testDisabledCheckmarkAndRPECompletionSaveWithoutRestOrPermission() throws {
        let h = Harness()
        let (context, engine, session, exercise) = try fixture(timer: h.timer)
        context.insert(UserSettings(defaultRestTimerSeconds: 150))
        let first = exercise.sortedSets[0]
        let second = try engine.addSet(to: exercise, context: context)
        let third = try engine.addSet(to: exercise, context: context)
        h.timer.setEnabled(false)
        try engine.toggleSetCompletion(first, context: context)
        try engine.applyActiveSetRPESelection(
            second, rpe: 8, preparedValues: .init(weight: 100, reps: 5), context: context)
        XCTAssertTrue(first.isCompleted)
        XCTAssertTrue(second.isCompleted)
        XCTAssertEqual(second.rpe, 8)
        enum SaveFailure: Error { case expected }
        XCTAssertThrowsError(
            try engine.toggleSetCompletion(third, context: context, save: { _ in throw SaveFailure.expected }))
        try engine.retrySetSave(in: session, context: context)
        XCTAssertTrue(third.isCompleted)
        XCTAssertNil(h.timer.current)
        XCTAssertNil(h.timer.restForReconciliation)
        XCTAssertNil(h.persisted)
        XCTAssertTrue(h.notifications.scheduled.isEmpty)
        XCTAssertTrue(h.notifications.authorizationRequests.isEmpty)
        XCTAssertEqual(h.alerts, 0)

        h.timer.setEnabled(true)
        XCTAssertNil(h.timer.current)
        let fourth = try engine.addSet(to: exercise, context: context)
        try engine.toggleSetCompletion(fourth, context: context)
        XCTAssertEqual(h.timer.current?.rest.setID, fourth.id)
        XCTAssertEqual(h.timer.current?.rest.remainingSeconds(at: h.now), 150)
    }

    func testSkippingRestAfterLastSetRestsOnlyWhileTheExerciseHasAnotherSet() throws {
        let h = Harness()
        let (context, engine, _, exercise) = try fixture(timer: h.timer)
        let first = exercise.sortedSets[0]
        let second = try engine.addSet(to: exercise, context: context)
        h.timer.setSkipsRestAfterLastSet(true)
        try engine.toggleSetCompletion(first, context: context)
        XCTAssertEqual(h.timer.current?.rest.setID, first.id)
        try engine.toggleSetCompletion(second, context: context)
        XCTAssertNil(h.timer.current, "The last set also ends the rest before it")
        XCTAssertNil(h.persisted)
        XCTAssertEqual(h.notifications.scheduled.count, 1)

        let third = try engine.addSet(to: exercise, context: context)
        XCTAssertNil(h.timer.current)
        _ = try engine.addSet(to: exercise, context: context)
        try engine.toggleSetCompletion(third, context: context)
        XCTAssertEqual(h.timer.current?.rest.setID, third.id)
    }

    func testDisablingDuringRestCancelsPresentationAlertsAndRestorableState() throws {
        let h = Harness()
        let (context, engine, session, exercise) = try fixture(timer: h.timer)
        let set = exercise.sortedSets[0]
        let slot = h.timer.slot(for: set.id)
        try engine.toggleSetCompletion(set, context: context)
        let rest = try XCTUnwrap(h.timer.current?.rest)
        h.timer.reportInlineVisibility(false, restID: rest.id)
        XCTAssertNotNil(h.timer.headerPeriod)
        h.timer.setEnabled(false)
        XCTAssertNil(h.timer.current)
        XCTAssertNil(slot.period)
        XCTAssertNil(h.timer.headerPeriod)
        XCTAssertNil(h.timer.restForReconciliation)
        XCTAssertNil(h.persisted)
        XCTAssertEqual(h.notifications.removals, 1)
        h.now = rest.endsAt.addingTimeInterval(1)
        h.timer.expireIfNeeded()
        h.timer.setScenePhase(.background)
        h.timer.setScenePhase(.foreground)
        XCTAssertEqual(h.alerts, 0)
        let restored = RestTimerCoordinator(
            restoredRest: rest, isEnabled: false, clock: { h.now }, notifications: h.notifications,
            schedulesTasks: false)
        restored.reconcile(with: session, ownerState: .resolving(ownerTokenIdentifier: nil))
        XCTAssertNil(restored.restForReconciliation)
        XCTAssertEqual(h.notifications.scheduled.count, 1)
    }

    func testDurationLookupUsesSettingsWithoutChangingThemWhenAdjusted() throws {
        let h = Harness()
        let (context, engine, _, exercise) = try fixture(timer: h.timer)
        let settings = UserSettings(defaultRestTimerSeconds: 150)
        context.insert(settings)
        try context.save()
        XCTAssertEqual(RestDurationLookup.seconds(settings: settings), 150)
        XCTAssertEqual(RestDurationLookup.seconds(settings: nil), 90)
        try engine.toggleSetCompletion(exercise.sortedSets[0], context: context)
        XCTAssertEqual(h.timer.current?.rest.remainingSeconds(at: h.now), 150)
        h.timer.adjust(by: 15)
        XCTAssertEqual(settings.defaultRestTimerSeconds, 150)
    }

    private func fixture(timer: RestTimerCoordinator) throws -> (
        ModelContext, ActiveWorkoutEngine, WorkoutSession, LoggedExercise
    ) {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = ModelContext(container)
        let engine = ActiveWorkoutEngine(restTimer: timer)
        let session = try engine.startBlankWorkout(context: context)
        let exercise = Exercise(name: "Bench", category: .strength, equipment: .barbell, primaryMuscleGroup: .chest)
        context.insert(exercise)
        let logged = try engine.addExercises([exercise], to: session, context: context)[0]
        return (context, engine, session, logged)
    }
}
