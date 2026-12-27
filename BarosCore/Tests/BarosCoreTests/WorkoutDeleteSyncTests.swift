import Foundation
import SwiftData
import XCTest
@testable import BarosCore

/// Deleting a workout, or removing one of its exercises, sends one tombstone
/// and leaves the records under it to the server. Each test runs the app's
/// real history service and sync coordinator on two simulated iPhones.
@MainActor
final class WorkoutDeleteSyncTests: XCTestCase {
    private var time = SimFleet.simulationEpoch
    private var server: SimServer!
    private var phone: SimDevice!
    private var otherPhone: SimDevice!
    private let history = WorkoutHistoryMutationService()

    override func setUp() async throws {
        server = SimServer(clock: { [unowned self] in time })
        let log = SimOperationLog()
        phone = try SimDevice(index: 0, server: server, log: log, seed: 1, simTime: { [unowned self] in time })
        otherPhone = try SimDevice(index: 1, server: server, log: log, seed: 2, simTime: { [unowned self] in time })
    }

    func testDeletingASyncedWorkoutSendsOneTombstoneAndDeletesEveryRecordOnBothPhones() async throws {
        let workout = try await syncedWorkout()

        try delete(workout, on: phone)
        XCTAssertEqual(entries(on: phone), [workout.id: .delete])
        try await sync(phone)

        XCTAssertEqual(server.tombstoneRequests, [id(workout.id)])
        let deletedAt = try XCTUnwrap(server.row(.workoutSession, id(workout.id))?.deletedAt)
        XCTAssertEqual(server.allRows.map(\.deletedAt), Array(repeating: deletedAt, count: 7))

        try await sync(otherPhone)
        try await sync(phone)
        try assertWorkoutDeletedEverywhere(recordCount: 7)
        XCTAssertEqual(server.tombstoneRequests.count, 1, "Pulling the server's deletes sends nothing back.")
    }

    func testDeletingAWorkoutReplacesAWaitingSetEdit() async throws {
        let workout = try await syncedWorkout()
        let set = try firstSet(of: workout)
        try changeWeight(of: set, in: workout, to: 150, on: phone)
        XCTAssertEqual(entries(on: phone), [workout.id: .update, set.id: .update])

        try delete(workout, on: phone)
        XCTAssertEqual(entries(on: phone), [workout.id: .delete, set.id: .delete])

        try await sync(phone)
        try await sync(otherPhone)
        try assertWorkoutDeletedEverywhere(recordCount: 7)
    }

    func testDeletingAWorkoutWhileASetUploadIsInFlightDeletesThatSet() async throws {
        let workout = try insertWorkout(on: phone, entryOwner: simOwner)
        await phone.startRun()
        var uploading: SyncOutboxEntry?
        while phone.isRunning, uploading == nil {
            await phone.stepRun()
            uploading = phone.activeEntries().first { $0.entityKind == .loggedSet && $0.status == .inFlight }
        }
        let setID = try XCTUnwrap(uploading?.entityID)

        // The live copy of the set is on its way to the server.
        try delete(workout, on: phone)
        XCTAssertEqual(
            entries(on: phone), [workout.id: .delete, setID: .delete],
            "The upload keeps its entry, and sets that were never sent need no delete."
        )
        try await phone.finishRun()
        XCTAssertNotNil(server.row(.loggedSet, id(setID)))

        try await sync(phone)
        try await sync(otherPhone)
        try assertWorkoutDeletedEverywhere()
    }

    func testDeletingAWorkoutDeletesSetsAnotherPhoneChangedAndAddedFirst() async throws {
        let workout = try await syncedWorkout()
        try delete(workout, on: phone)

        time += 60
        let theirs = try workouts(on: otherPhone)[0]
        var draft = CompletedWorkoutEditDraft(session: theirs)
        draft.exercises[0].sets[0].weight = 150
        draft.exercises[0].sets.append(CompletedWorkoutEditSetDraft(orderIndex: 2, weight: 155, reps: 5, isCompleted: true))
        try save(draft, for: theirs, on: otherPhone)
        try await sync(otherPhone)
        XCTAssertEqual(server.allRows.count, 8)
        XCTAssertTrue(server.allRows.allSatisfy { $0.deletedAt == nil })

        try await sync(phone)
        try await sync(otherPhone)
        try assertWorkoutDeletedEverywhere(recordCount: 8)
    }

    func testDeletingAWorkoutFinishedBeforeSigningInDeletesEveryRecord() async throws {
        let workout = try insertWorkout(on: phone, entryOwner: nil)

        // Signed in now, but no sync has claimed the waiting uploads yet.
        try delete(workout, on: phone)

        try await sync(phone)
        try await sync(otherPhone)
        XCTAssertNotNil(server.row(.workoutSession, id(workout.id))?.deletedAt)
        XCTAssertTrue(server.allRows.allSatisfy { $0.deletedAt != nil })
        XCTAssertTrue(otherPhone.visible().isEmpty)
    }

    func testRemovingAnExerciseSendsOneTombstoneAndDeletesItsSetsOnBothPhones() async throws {
        let workout = try await syncedWorkout()
        let removed = workout.sortedLoggedExercises[0]
        let kept = workout.sortedLoggedExercises[1]
        let removedSetIDs = removed.sets.map(\.id)

        time += 60
        var draft = CompletedWorkoutEditDraft(session: workout)
        draft.removeExercises([removed.id])
        try save(draft, for: workout, on: phone)
        try await sync(phone)
        try await sync(otherPhone)

        XCTAssertEqual(server.tombstoneRequests, [id(removed.id)])
        for setID in removedSetIDs {
            XCTAssertNotNil(server.row(.loggedSet, id(setID))?.deletedAt)
        }
        let theirs = try workouts(on: otherPhone)[0]
        XCTAssertEqual(theirs.sortedLoggedExercises.map(\.id), [kept.id])
        XCTAssertEqual(theirs.sortedLoggedExercises[0].sortedSets.count, 2)
        let theirRemoved = try XCTUnwrap(theirs.loggedExercises.first { $0.id == removed.id })
        XCTAssertEqual(theirRemoved.sets.count, 2)
        XCTAssertTrue(theirRemoved.sets.allSatisfy(\.isDeleted))
    }

    // MARK: - Uploads that failed

    func testDeletingAWorkoutDeletesASetWhoseEditFailed() async throws {
        let workout = try await syncedWorkout()
        let set = try firstSet(of: workout)
        try changeWeight(of: set, in: workout, to: 150, on: phone)
        try await rejectUploads(of: set.id, until: .failed)
        try await assertDeletingSendsDelete(of: set.id, in: workout)
    }

    func testDeletingAWorkoutDeletesASetWhoseEditIsBlocked() async throws {
        let workout = try await syncedWorkout()
        let set = try firstSet(of: workout)
        try changeWeight(of: set, in: workout, to: 150, on: phone)
        try await rejectUploads(of: set.id, until: .blocked)
        try await assertDeletingSendsDelete(of: set.id, in: workout)
    }

    func testDeletingAWorkoutDeletesASetTheServerNeverAccepted() async throws {
        let workout = try insertWorkout(on: phone, entryOwner: simOwner)
        let set = try firstSet(of: workout)
        try await rejectUploads(of: set.id, until: .blocked)
        XCTAssertNil(server.row(.loggedSet, id(set.id)))
        try await assertDeletingSendsDelete(of: set.id, in: workout)
    }

    func testDeletingAWorkoutTheServerNeverAcceptedLeavesNothingToUpload() async throws {
        let workout = try insertWorkout(on: phone, entryOwner: simOwner)
        try await rejectUploads(of: workout.id, until: .blocked)

        try delete(workout, on: phone)
        XCTAssertEqual(entries(on: phone), [workout.id: .delete], "Its exercises and sets were never sent.")
        try await sync(phone)
        try await sync(otherPhone)
        XCTAssertEqual(server.allRows.map(\.clientId), [id(workout.id)])
        try assertWorkoutDeletedEverywhere()
    }

    func testDeletingAWorkoutDeletesASetWhoseUploadReplyWasLost() async throws {
        let workout = try insertWorkout(on: phone, entryOwner: simOwner)
        await phone.startRun()
        while phone.isRunning, !server.allRows.contains(where: { $0.kind == .loggedSet }) {
            await phone.stepRun()
        }
        phone.dropResponseRate = 1
        try await phone.finishRun()
        phone.dropResponseRate = 0
        let uploaded = try XCTUnwrap(server.allRows.first { $0.kind == .loggedSet })
        let waiting = try XCTUnwrap(phone.activeEntries().first { id($0.entityID) == uploaded.clientId })
        XCTAssertEqual(waiting.operation, .create, "The phone does not know the server has this set.")

        try delete(workout, on: phone)
        XCTAssertEqual(entries(on: phone), [workout.id: .delete, waiting.entityID: .delete])
        try await sync(phone)
        try await sync(otherPhone)
        try assertWorkoutDeletedEverywhere()
    }

    func testASetUploadThatReachesTheServerAfterTheDeleteStaysDeleted() async throws {
        let workout = try await syncedWorkout()
        let theirs = try workouts(on: otherPhone)[0]
        let theirSet = try firstSet(of: theirs)
        try changeWeight(of: theirSet, in: theirs, to: 150, on: otherPhone)
        await otherPhone.startRun()
        while otherPhone.isRunning, !otherPhone.activeEntries().contains(where: { $0.entityKind == .loggedSet && $0.status == .inFlight }) {
            await otherPhone.stepRun()
        }
        XCTAssertTrue(otherPhone.isRunning)

        time += 60
        try delete(workout, on: phone)
        try await sync(phone)
        try await otherPhone.finishRun()

        try await sync(otherPhone)
        try await sync(phone)
        try assertWorkoutDeletedEverywhere(recordCount: 7)
    }

    // MARK: - Signed out

    func testDeletingAnUnqueuedWorkoutWhileSignedOutSendsOneTombstoneAfterSignIn() async throws {
        let workout = try insertWorkout(on: phone, entryOwner: nil, isQueued: false)

        try delete(workout, on: phone, owner: nil)
        XCTAssertEqual(entries(on: phone), [workout.id: .delete])

        try await sync(phone)
        try await sync(otherPhone)
        XCTAssertEqual(server.tombstoneRequests, [id(workout.id)])
        XCTAssertEqual(server.allRows.map(\.clientId), [id(workout.id)])
        try assertWorkoutDeletedEverywhere()
    }

    func testRemovingAnExerciseWhileSignedOutNeverUploadsItAfterSignIn() async throws {
        let workout = try insertWorkout(on: phone, entryOwner: nil)
        try await assertRemovingFirstExerciseKeepsTheRest(of: workout, owner: nil, waitingAfterwards: 4)
    }

    func testRemovingAnExerciseFromAnUnqueuedWorkoutWhileSignedOutQueuesNothing() async throws {
        let workout = try insertWorkout(on: phone, entryOwner: nil, isQueued: false)
        try await assertRemovingFirstExerciseKeepsTheRest(of: workout, owner: nil, waitingAfterwards: 0)
    }

    func testRemovingAnExerciseFromAWorkoutFinishedBeforeSigningInDeletesItsSets() async throws {
        let workout = try insertWorkout(on: phone, entryOwner: nil)
        // The uploads queued while signed out wait beside the ones this edit queues.
        try await assertRemovingFirstExerciseKeepsTheRest(of: workout, owner: simOwner, waitingAfterwards: 7)
    }

    // MARK: - Helpers

    /// Runs sync with the record's uploads rejected until its entry gets there.
    private func rejectUploads(of recordID: UUID, until status: SyncOutboxStatus) async throws {
        server.poisonIDs = [id(recordID)]
        for _ in 0 ..< 20 where phone.activeEntries().first(where: { $0.entityID == recordID })?.status != status {
            time += SyncRejectionPolicy.maxBackoff
            await phone.startRun()
            try await phone.finishRun()
        }
        XCTAssertEqual(phone.activeEntries().first { $0.entityID == recordID }?.status, status)
    }

    private func assertDeletingSendsDelete(of setID: UUID, in workout: WorkoutSession) async throws {
        try delete(workout, on: phone)
        XCTAssertEqual(entries(on: phone), [workout.id: .delete, setID: .delete])
        try await sync(phone)
        try await sync(otherPhone)
        try assertWorkoutDeletedEverywhere(recordCount: 7)
    }

    private func assertRemovingFirstExerciseKeepsTheRest(
        of workout: WorkoutSession, owner: String?, waitingAfterwards: Int
    ) async throws {
        let removed = workout.sortedLoggedExercises[0]
        let kept = workout.sortedLoggedExercises[1]
        let keptIDs = [workout.id, kept.id] + kept.sets.map(\.id)
        time += 60
        var draft = CompletedWorkoutEditDraft(session: workout)
        draft.removeExercises([removed.id])
        try save(draft, for: workout, on: phone, owner: owner)
        XCTAssertEqual(entries(on: phone).count, waitingAfterwards, "\(phone.outboxSummary())")

        try await sync(phone)
        try await sync(otherPhone)
        XCTAssertEqual(Set(server.allRows.filter { $0.deletedAt == nil }.map(\.clientId)), Set(keptIDs.map(id)))
        for device in [phone!, otherPhone!] {
            let live = device.allRecords().filter { $0.stamped.deletedAt == nil }.map(\.id)
            XCTAssertEqual(Set(live), Set(keptIDs.map(id)), device.name)
        }
    }

    /// Two exercises of two sets each: 7 records, on both phones and the server.
    private func syncedWorkout() async throws -> WorkoutSession {
        let workout = try insertWorkout(on: phone, entryOwner: simOwner)
        try await sync(phone)
        try await sync(otherPhone)
        XCTAssertEqual(server.allRows.count, 7)
        XCTAssertEqual(otherPhone.visible().count, 7)
        time += 60
        return workout
    }

    private func insertWorkout(on phone: SimDevice, entryOwner: String?, isQueued: Bool = true) throws -> WorkoutSession {
        let date = phone.nowDate
        let context = phone.context
        let workout = WorkoutSession(
            title: "Push", startedAt: date, endedAt: date.addingTimeInterval(60), durationSeconds: 60,
            status: .completed, source: .blank, createdAt: date, updatedAt: date, syncOwnerTokenIdentifier: entryOwner
        )
        context.insert(workout)
        var records = [SyncOutboxRecorder.CreateRecord(entityKind: .workoutSession, entityID: workout.id)]
        for exerciseIndex in 0 ..< 2 {
            let loggedExercise = LoggedExercise(
                orderIndex: exerciseIndex, exercise: nil, exerciseSnapshotName: "Bench Press", createdAt: date, updatedAt: date
            )
            context.insert(loggedExercise)
            loggedExercise.session = workout
            workout.loggedExercises.append(loggedExercise)
            records.append(.init(entityKind: .loggedExercise, entityID: loggedExercise.id))
            for setIndex in 0 ..< 2 {
                let set = LoggedSet(
                    orderIndex: setIndex, weight: 100, reps: 5, isCompleted: true, completedAt: date, createdAt: date, updatedAt: date
                )
                context.insert(set)
                set.loggedExercise = loggedExercise
                loggedExercise.sets.append(set)
                records.append(.init(entityKind: .loggedSet, entityID: set.id))
            }
        }
        if isQueued {
            try SyncOutboxRecorder().recordCreates(records, ownerTokenIdentifier: entryOwner, context: context, now: date)
        }
        try context.save()
        return workout
    }

    private func delete(_ workout: WorkoutSession, on phone: SimDevice, owner: String? = simOwner) throws {
        try history.deleteWorkoutHistory(workout, ownerTokenIdentifier: owner, context: phone.context, now: phone.nowDate)
    }

    private func changeWeight(of set: LoggedSet, in workout: WorkoutSession, to weight: Double, on phone: SimDevice) throws {
        var draft = CompletedWorkoutEditDraft(session: workout)
        XCTAssertEqual(draft.exercises[0].sets[0].id, set.id)
        draft.exercises[0].sets[0].weight = weight
        try save(draft, for: workout, on: phone)
    }

    private func save(
        _ draft: CompletedWorkoutEditDraft, for workout: WorkoutSession, on phone: SimDevice, owner: String? = simOwner
    ) throws {
        try history.saveCompletedWorkoutEdit(
            draft, for: workout, ownerTokenIdentifier: owner, context: phone.context, now: phone.nowDate
        )
    }

    /// Runs sync until nothing waits, as the scheduler does.
    private func sync(_ phone: SimDevice, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0 ..< 5 {
            await phone.startRun()
            try await phone.finishRun()
            if phone.activeEntries().isEmpty { return }
        }
        XCTFail("Still waiting: \(phone.outboxSummary())", file: file, line: line)
    }

    private func assertWorkoutDeletedEverywhere(recordCount: Int? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
        if let recordCount { XCTAssertEqual(server.allRows.count, recordCount, file: file, line: line) }
        XCTAssertTrue(server.allRows.allSatisfy { $0.deletedAt != nil }, "A record is still live on the server.", file: file, line: line)
        for device in [phone!, otherPhone!] {
            let live = device.allRecords().filter { $0.stamped.deletedAt == nil }.map(\.key)
            XCTAssertEqual(live, [], "Still live on \(device.name).", file: file, line: line)
        }
    }

    private func workouts(on phone: SimDevice) throws -> [WorkoutSession] {
        try phone.context.fetch(FetchDescriptor<WorkoutSession>())
    }

    private func firstSet(of workout: WorkoutSession) throws -> LoggedSet {
        try XCTUnwrap(workout.sortedLoggedExercises.first?.sortedSets.first)
    }

    private func entries(on phone: SimDevice) -> [UUID: SyncOperation] {
        Dictionary(phone.activeEntries().compactMap { entry in entry.operation.map { (entry.entityID, $0) } }, uniquingKeysWith: { $1 })
    }

    private func id(_ uuid: UUID) -> String { uuid.uuidString.lowercased() }
}
