import SwiftData
import XCTest
@testable import BarosCore

@MainActor
final class SyncCoordinatorTests: XCTestCase {
    func testFirstRunClaimsUnownedSettingsExercisesAndOutboxEntries() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let settings = UserSettings(id: UUID(uuidString: "00000000-0000-0000-0000-000000002001")!)
        let exercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000002002")!,
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest"
        )
        context.insert(settings)
        context.insert(exercise)
        try SyncOutboxRecorder().recordUpdate(
            entityKind: .userSettings,
            entityID: settings.id,
            ownerTokenIdentifier: nil,
            context: context,
            now: Date(timeIntervalSince1970: 100)
        )
        try context.save()

        let coordinator = SyncCoordinator(client: FakeSyncClient())
        try coordinator.prepareForSync(ownerTokenIdentifier: "issuer|owner_a", context: context)

        let entries = try context.fetch(FetchDescriptor<SyncOutboxEntry>())
        XCTAssertEqual(settings.syncOwnerTokenIdentifier, "issuer|owner_a")
        XCTAssertEqual(exercise.syncOwnerTokenIdentifier, "issuer|owner_a")
        XCTAssertEqual(entries.first?.ownerTokenIdentifier, "issuer|owner_a")
    }

    func testBootstrappedPrepareDoesNotClaimOwnerlessSeedDefaultsWithoutLocalIntent() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let state = SyncCursorState(
            ownerTokenIdentifier: "issuer|owner_a",
            hasBootstrappedSettingsExercises: true
        )
        let exercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000002005")!,
            seedIdentifier: "bench-press",
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            isSeeded: true
        )
        context.insert(state)
        context.insert(exercise)
        try context.save()

        let coordinator = SyncCoordinator(client: FakeSyncClient())
        try coordinator.prepareForSync(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertNil(exercise.syncOwnerTokenIdentifier)
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testBootstrappedPrepareClaimsOwnerlessRowsWithLocalIntent() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let state = SyncCursorState(
            ownerTokenIdentifier: "issuer|owner_a",
            hasBootstrappedSettingsExercises: true
        )
        let exercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000002006")!,
            seedIdentifier: "bench-press",
            name: "Local Renamed Bench",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            isSeeded: true
        )
        context.insert(state)
        context.insert(exercise)
        try SyncOutboxRecorder().recordUpdate(
            entityKind: .exercise,
            entityID: exercise.id,
            ownerTokenIdentifier: nil,
            context: context,
            now: Date(timeIntervalSince1970: 100)
        )
        try context.save()

        let coordinator = SyncCoordinator(client: FakeSyncClient())
        try coordinator.prepareForSync(ownerTokenIdentifier: "issuer|owner_a", context: context)

        let entry = try XCTUnwrap(context.fetch(FetchDescriptor<SyncOutboxEntry>()).first)
        XCTAssertEqual(exercise.syncOwnerTokenIdentifier, "issuer|owner_a")
        XCTAssertEqual(entry.ownerTokenIdentifier, "issuer|owner_a")
    }

    func testPrepareReturnsRelevantInFlightEntriesToPending() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let entry = SyncOutboxEntry(
            entityKind: .exercise,
            entityID: UUID(uuidString: "00000000-0000-0000-0000-000000002003")!,
            operation: .update,
            status: .inFlight,
            ownerTokenIdentifier: "issuer|owner_a",
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 200)
        )
        context.insert(entry)
        try context.save()

        let coordinator = SyncCoordinator(client: FakeSyncClient())
        try coordinator.prepareForSync(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertEqual(entry.status, .pending)
    }

    func testPrepareDoesNotClaimNilOwnerOutboxEntryForRecordOwnedByDifferentOwner() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000002004")!,
            name: "Squat",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Quads"
        )
        exercise.syncOwnerTokenIdentifier = "issuer|owner_a"
        context.insert(exercise)
        let entry = SyncOutboxEntry(
            entityKind: .exercise,
            entityID: exercise.id,
            operation: .update,
            ownerTokenIdentifier: nil,
            now: Date(timeIntervalSince1970: 100)
        )
        context.insert(entry)
        try context.save()

        let coordinator = SyncCoordinator(client: FakeSyncClient())
        try coordinator.prepareForSync(ownerTokenIdentifier: "issuer|owner_b", context: context)

        XCTAssertEqual(exercise.syncOwnerTokenIdentifier, "issuer|owner_a")
        XCTAssertNil(entry.ownerTokenIdentifier)
    }

    func testRunPushesSettingsAndExerciseEntriesThenRemovesOutbox() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let settings = UserSettings(id: UUID(uuidString: "00000000-0000-0000-0000-000000003001")!)
        let exercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000003002")!,
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest"
        )
        context.insert(settings)
        context.insert(exercise)
        let recorder = SyncOutboxRecorder()
        try recorder.recordUpdate(entityKind: .userSettings, entityID: settings.id, ownerTokenIdentifier: "issuer|owner_a", context: context, now: Date(timeIntervalSince1970: 100))
        try recorder.recordCreate(entityKind: .exercise, entityID: exercise.id, ownerTokenIdentifier: "issuer|owner_a", context: context, now: Date(timeIntervalSince1970: 100))
        try context.save()

        let client = FakeSyncClient()
        let coordinator = SyncCoordinator(client: client)
        try await coordinator.run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertEqual(client.upsertedSettings.count, 1)
        XCTAssertEqual(client.upsertedSettings.first?.clientId, settings.id.uuidString.lowercased())
        XCTAssertEqual(client.upsertedExercises.count, 1)
        XCTAssertEqual(client.upsertedExercises.first?.clientId, exercise.id.uuidString.lowercased())
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testRunPushesCompletedWorkoutGraphInParentFirstOrder() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let exercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000005001")!,
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            syncOwnerTokenIdentifier: owner
        )
        let session = WorkoutSession(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000005002")!,
            title: "Push",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 200)
        )
        let loggedExercise = LoggedExercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000005003")!,
            orderIndex: 0,
            exercise: exercise,
            createdAt: Date(timeIntervalSince1970: 110),
            updatedAt: Date(timeIntervalSince1970: 210)
        )
        let set = LoggedSet(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000005004")!,
            orderIndex: 0,
            weight: 185,
            reps: 5,
            kind: .working,
            isCompleted: true,
            createdAt: Date(timeIntervalSince1970: 120),
            updatedAt: Date(timeIntervalSince1970: 220)
        )
        loggedExercise.session = session
        set.loggedExercise = loggedExercise
        loggedExercise.sets.append(set)
        session.loggedExercises.append(loggedExercise)
        context.insert(exercise)
        context.insert(session)
        context.insert(loggedExercise)
        context.insert(set)
        let recorder = SyncOutboxRecorder()
        try recorder.recordCreate(entityKind: .loggedSet, entityID: set.id, ownerTokenIdentifier: owner, context: context, now: Date(timeIntervalSince1970: 300))
        try recorder.recordCreate(entityKind: .loggedExercise, entityID: loggedExercise.id, ownerTokenIdentifier: owner, context: context, now: Date(timeIntervalSince1970: 301))
        try recorder.recordCreate(entityKind: .workoutSession, entityID: session.id, ownerTokenIdentifier: owner, context: context, now: Date(timeIntervalSince1970: 302))
        try context.save()

        let client = FakeSyncClient()
        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(client.operationLog, [
            "upsertWorkoutSession:\(session.id.uuidString.lowercased())",
            "upsertLoggedExercise:\(loggedExercise.id.uuidString.lowercased())",
            "upsertLoggedSet:\(set.id.uuidString.lowercased())",
        ])
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testRunTombstonesDeletedWorkoutGraphEntriesInDependencyOrderWithLocalDeletionTimestamp() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let deletedAt = Date(timeIntervalSince1970: 300)
        let exercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000005401")!,
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            syncOwnerTokenIdentifier: owner
        )
        let session = WorkoutSession(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000005402")!,
            title: "Deleted Push",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: deletedAt,
            deletedAt: deletedAt,
            syncOwnerTokenIdentifier: owner
        )
        let loggedExercise = LoggedExercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000005403")!,
            orderIndex: 0,
            exercise: exercise,
            createdAt: Date(timeIntervalSince1970: 110),
            updatedAt: deletedAt,
            deletedAt: deletedAt
        )
        let set = LoggedSet(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000005404")!,
            orderIndex: 0,
            weight: 185,
            reps: 5,
            kind: .working,
            isCompleted: true,
            createdAt: Date(timeIntervalSince1970: 120),
            updatedAt: deletedAt,
            deletedAt: deletedAt
        )
        loggedExercise.session = session
        set.loggedExercise = loggedExercise
        loggedExercise.sets.append(set)
        session.loggedExercises.append(loggedExercise)
        context.insert(exercise)
        context.insert(session)
        context.insert(loggedExercise)
        context.insert(set)
        let recorder = SyncOutboxRecorder()
        try recorder.recordDelete(entityKind: .loggedSet, entityID: set.id, ownerTokenIdentifier: owner, context: context, now: deletedAt)
        try recorder.recordDelete(entityKind: .loggedExercise, entityID: loggedExercise.id, ownerTokenIdentifier: owner, context: context, now: deletedAt)
        try recorder.recordDelete(entityKind: .workoutSession, entityID: session.id, ownerTokenIdentifier: owner, context: context, now: deletedAt)
        try context.save()

        let client = FakeSyncClient()
        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(client.tombstones.map(\.0), [.loggedSet, .loggedExercise, .workoutSession])
        XCTAssertEqual(client.tombstones.map(\.1), [set.id, loggedExercise.id, session.id])
        XCTAssertEqual(client.tombstones.map(\.2), [deletedAt, deletedAt, deletedAt])
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testFirstWorkoutGraphRunBootstrapsLocalCompletedWorkoutWhenRemoteGraphIsEmpty() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let session = WorkoutSession(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000007001")!,
            title: "Local Push",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank
        )
        context.insert(session)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(client.upsertedWorkoutSessions.map(\.clientId), [session.id.uuidString.lowercased()])
        let state = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)
        XCTAssertTrue(state.hasBootstrappedWorkoutGraph)
    }

    func testIncompleteOrphanOnlyPrePullLeavesWorkoutGraphBootstrapRetryable() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let session = WorkoutSession(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000007041")!,
            title: "Retryable Local Push",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank
        )
        context.insert(session)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: "00000000-0000-0000-0000-000000007042",
                        createdAt: 1,
                        updatedAt: 2,
                        deletedAt: nil,
                        serverUpdatedAt: 50,
                        sessionClientId: "00000000-0000-0000-0000-000000007043",
                        exerciseClientId: nil,
                        orderIndex: 0,
                        exerciseSnapshotName: "Standing Calf Raise",
                        exerciseSnapshotEquipmentRaw: "machine",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "legs",
                        hasSnapshotMetadata: true,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 0, loggedExercises: 50, loggedSets: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 0, loggedExercises: 0, loggedSets: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
        ]

        let coordinator = SyncCoordinator(client: client)
        let firstResult = try await coordinator.run(ownerTokenIdentifier: owner, context: context)
        let stateAfterIncompletePull = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)

        XCTAssertTrue(firstResult.hasIncompleteRemotePull)
        XCTAssertFalse(stateAfterIncompletePull.hasBootstrappedWorkoutGraph)
        XCTAssertTrue(client.upsertedWorkoutSessions.isEmpty)

        let secondResult = try await coordinator.run(ownerTokenIdentifier: owner, context: context)
        let stateAfterCleanRetry = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)

        XCTAssertFalse(secondResult.hasIncompleteRemotePull)
        XCTAssertEqual(client.upsertedWorkoutSessions.map(\.clientId), [session.id.uuidString.lowercased()])
        XCTAssertTrue(stateAfterCleanRetry.hasBootstrappedWorkoutGraph)
    }

    func testCursorOnlyChildTombstoneDoesNotCompleteWorkoutGraphBootstrap() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let session = WorkoutSession(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000007061")!,
            title: "Local Completed",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank
        )
        context.insert(session)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: "00000000-0000-0000-0000-000000007062",
                        createdAt: 1,
                        updatedAt: 2,
                        deletedAt: 3,
                        serverUpdatedAt: 40,
                        sessionClientId: "00000000-0000-0000-0000-000000007063",
                        exerciseClientId: nil,
                        orderIndex: 0,
                        exerciseSnapshotName: "Deleted Orphan",
                        exerciseSnapshotEquipmentRaw: "",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "",
                        hasSnapshotMetadata: false,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    ),
                    LoggedExerciseSyncRecord(
                        clientId: "00000000-0000-0000-0000-000000007064",
                        createdAt: 1,
                        updatedAt: 2,
                        deletedAt: nil,
                        serverUpdatedAt: 50,
                        sessionClientId: "00000000-0000-0000-0000-000000007065",
                        exerciseClientId: nil,
                        orderIndex: 1,
                        exerciseSnapshotName: "Active Orphan",
                        exerciseSnapshotEquipmentRaw: "",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "",
                        hasSnapshotMetadata: false,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [],
                cursors: SyncChangeCursors(
                    userSettings: 0,
                    exercises: 0,
                    workoutSessions: 0,
                    loggedExercises: 50,
                    loggedSets: 0
                ),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 0, loggedExercises: 0, loggedSets: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
        ]

        let coordinator = SyncCoordinator(client: client)
        let firstResult = try await coordinator.run(ownerTokenIdentifier: owner, context: context)
        let stateAfterCursorOnlyPull = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)

        XCTAssertTrue(firstResult.hasIncompleteRemotePull)
        XCTAssertFalse(stateAfterCursorOnlyPull.hasBootstrappedWorkoutGraph)
        XCTAssertTrue(client.upsertedWorkoutSessions.isEmpty)

        let secondResult = try await coordinator.run(ownerTokenIdentifier: owner, context: context)
        let stateAfterCleanRetry = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)

        XCTAssertFalse(secondResult.hasIncompleteRemotePull)
        XCTAssertEqual(client.upsertedWorkoutSessions.map(\.clientId), [session.id.uuidString.lowercased()])
        XCTAssertTrue(stateAfterCleanRetry.hasBootstrappedWorkoutGraph)
    }

    func testPostPushPullCanClearBootstrapIncompleteRemotePull() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let settings = UserSettings(id: UUID(uuidString: "00000000-0000-0000-0000-000000007051")!)
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000007052")!
        let loggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000007053")!
        context.insert(settings)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: loggedExerciseID.uuidString.lowercased(),
                        createdAt: 1,
                        updatedAt: 2,
                        deletedAt: nil,
                        serverUpdatedAt: 50,
                        sessionClientId: sessionID.uuidString.lowercased(),
                        exerciseClientId: nil,
                        orderIndex: 0,
                        exerciseSnapshotName: "Standing Calf Raise",
                        exerciseSnapshotEquipmentRaw: "machine",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "legs",
                        hasSnapshotMetadata: true,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 0, loggedExercises: 50, loggedSets: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: sessionID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 70,
                        title: "Recovered Parent",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    )
                ],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: loggedExerciseID.uuidString.lowercased(),
                        createdAt: 1,
                        updatedAt: 2,
                        deletedAt: nil,
                        serverUpdatedAt: 50,
                        sessionClientId: sessionID.uuidString.lowercased(),
                        exerciseClientId: nil,
                        orderIndex: 0,
                        exerciseSnapshotName: "Standing Calf Raise",
                        exerciseSnapshotEquipmentRaw: "machine",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "legs",
                        hasSnapshotMetadata: true,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 70, loggedExercises: 50, loggedSets: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
        ]

        let result = try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        let state = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)
        let loggedExercises = try context.fetch(FetchDescriptor<LoggedExercise>())
        XCTAssertFalse(result.hasIncompleteRemotePull)
        XCTAssertEqual(client.upsertedSettings.map(\.clientId), [settings.id.uuidString.lowercased()])
        XCTAssertEqual(client.fetchRequests.map(\.cursors.loggedExercises), [0, 0])
        XCTAssertEqual(state.loggedExercisesCursor, 50)
        XCTAssertNotNil(loggedExercises.first { $0.id == loggedExerciseID })
    }

    func testFirstWorkoutGraphRunDoesNotBulkUploadOwnerlessLocalWorkoutWhenRemoteGraphExists() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let localSession = WorkoutSession(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000007101")!,
            title: "Local Push",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank
        )
        let remoteSessionID = UUID(uuidString: "00000000-0000-0000-0000-000000007102")!
        context.insert(localSession)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: remoteSessionID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 30,
                        title: "Remote Push",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    ),
                ],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 30),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertTrue(client.upsertedWorkoutSessions.isEmpty)
        XCTAssertEqual(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).count, 0)
        XCTAssertNotNil(try context.fetch(FetchDescriptor<WorkoutSession>()).first { $0.id == remoteSessionID })
    }

    func testFirstWorkoutGraphRunClaimsOwnerlessWorkoutOutboxWhenRemoteGraphExists() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let localSession = WorkoutSession(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000007111")!,
            title: "Signed Out Local",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank
        )
        let loggedExercise = LoggedExercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000007112")!,
            orderIndex: 0,
            exerciseSnapshotName: "Bench Press"
        )
        let set = LoggedSet(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000007113")!,
            orderIndex: 0,
            weight: 185,
            reps: 5,
            isCompleted: true
        )
        loggedExercise.session = localSession
        set.loggedExercise = loggedExercise
        localSession.loggedExercises.append(loggedExercise)
        loggedExercise.sets.append(set)
        context.insert(localSession)
        context.insert(loggedExercise)
        context.insert(set)
        let recorder = SyncOutboxRecorder()
        try recorder.recordCreate(entityKind: .workoutSession, entityID: localSession.id, ownerTokenIdentifier: nil, context: context, now: Date(timeIntervalSince1970: 201))
        try recorder.recordCreate(entityKind: .loggedExercise, entityID: loggedExercise.id, ownerTokenIdentifier: nil, context: context, now: Date(timeIntervalSince1970: 202))
        try recorder.recordCreate(entityKind: .loggedSet, entityID: set.id, ownerTokenIdentifier: nil, context: context, now: Date(timeIntervalSince1970: 203))
        try context.save()

        let remoteSessionID = UUID(uuidString: "00000000-0000-0000-0000-000000007114")!
        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: remoteSessionID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 30,
                        title: "Remote Push",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    ),
                ],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 30),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(client.operationLog, [
            "upsertWorkoutSession:\(localSession.id.uuidString.lowercased())",
            "upsertLoggedExercise:\(loggedExercise.id.uuidString.lowercased())",
            "upsertLoggedSet:\(set.id.uuidString.lowercased())",
        ])
        XCTAssertEqual(localSession.syncOwnerTokenIdentifier, owner)
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testFirstWorkoutGraphRunClaimsOwnerlessWorkoutOutboxWhenRemoteGraphIsEmpty() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let session = WorkoutSession(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000007121")!,
            title: "Signed Out Local",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank
        )
        let loggedExercise = LoggedExercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000007122")!,
            orderIndex: 0,
            exerciseSnapshotName: "Bench Press"
        )
        let set = LoggedSet(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000007123")!,
            orderIndex: 0,
            weight: 185,
            reps: 5,
            isCompleted: true
        )
        loggedExercise.session = session
        set.loggedExercise = loggedExercise
        session.loggedExercises.append(loggedExercise)
        loggedExercise.sets.append(set)
        context.insert(session)
        context.insert(loggedExercise)
        context.insert(set)
        let recorder = SyncOutboxRecorder()
        try recorder.recordCreate(entityKind: .workoutSession, entityID: session.id, ownerTokenIdentifier: nil, context: context, now: Date(timeIntervalSince1970: 201))
        try recorder.recordCreate(entityKind: .loggedExercise, entityID: loggedExercise.id, ownerTokenIdentifier: nil, context: context, now: Date(timeIntervalSince1970: 202))
        try recorder.recordCreate(entityKind: .loggedSet, entityID: set.id, ownerTokenIdentifier: nil, context: context, now: Date(timeIntervalSince1970: 203))
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(client.operationLog, [
            "upsertWorkoutSession:\(session.id.uuidString.lowercased())",
            "upsertLoggedExercise:\(loggedExercise.id.uuidString.lowercased())",
            "upsertLoggedSet:\(set.id.uuidString.lowercased())",
        ])
        XCTAssertEqual(session.syncOwnerTokenIdentifier, owner)
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testFirstWorkoutGraphRunDoesNotBulkUploadOwnerlessLocalWorkoutForDifferentLocalOwner() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let previousOwner = "issuer|owner_a"
        let currentOwner = "issuer|owner_b"
        let localSession = WorkoutSession(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000007201")!,
            title: "Previous Owner Push",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank
        )
        context.insert(SyncCursorState(
            ownerTokenIdentifier: previousOwner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        ))
        context.insert(UserSettings(syncOwnerTokenIdentifier: previousOwner))
        context.insert(localSession)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: currentOwner, context: context)

        XCTAssertTrue(client.upsertedWorkoutSessions.isEmpty)
        XCTAssertEqual(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).count, 0)
        let currentOwnerState = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>())
            .first { $0.ownerTokenIdentifier == currentOwner })
        XCTAssertFalse(currentOwnerState.hasBootstrappedWorkoutGraph)
    }

    func testRunSkipsActiveWorkoutSessionOutboxEntry() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let session = WorkoutSession(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000005101")!,
            title: "Active",
            startedAt: Date(timeIntervalSince1970: 100),
            status: .active,
            source: .blank
        )
        context.insert(session)
        try SyncOutboxRecorder().recordCreate(
            entityKind: .workoutSession,
            entityID: session.id,
            ownerTokenIdentifier: owner,
            context: context,
            now: Date(timeIntervalSince1970: 200)
        )
        try context.save()

        let client = FakeSyncClient()
        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertTrue(client.upsertedWorkoutSessions.isEmpty)
        XCTAssertTrue(client.tombstones.isEmpty)
    }

    func testRunSkipsLoggedExerciseWithoutSessionParent() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let exercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000005201")!,
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            syncOwnerTokenIdentifier: owner
        )
        let loggedExercise = LoggedExercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000005202")!,
            orderIndex: 0,
            exercise: exercise
        )
        context.insert(exercise)
        context.insert(loggedExercise)
        try SyncOutboxRecorder().recordCreate(
            entityKind: .loggedExercise,
            entityID: loggedExercise.id,
            ownerTokenIdentifier: owner,
            context: context,
            now: Date(timeIntervalSince1970: 200)
        )
        try context.save()

        let client = FakeSyncClient()
        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertTrue(client.upsertedLoggedExercises.isEmpty)
        XCTAssertFalse(client.operationLog.contains { $0.hasPrefix("upsertLoggedExercise:") })
    }

    func testRunSkipsLoggedSetWithoutWorkoutSessionParent() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let loggedExercise = LoggedExercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000005301")!,
            orderIndex: 0
        )
        let set = LoggedSet(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000005302")!,
            orderIndex: 0,
            weight: 185,
            reps: 5,
            kind: .working,
            isCompleted: true
        )
        set.loggedExercise = loggedExercise
        loggedExercise.sets.append(set)
        context.insert(loggedExercise)
        context.insert(set)
        try SyncOutboxRecorder().recordCreate(
            entityKind: .loggedSet,
            entityID: set.id,
            ownerTokenIdentifier: owner,
            context: context,
            now: Date(timeIntervalSince1970: 200)
        )
        try context.save()

        let client = FakeSyncClient()
        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertTrue(client.upsertedLoggedSets.isEmpty)
        XCTAssertFalse(client.operationLog.contains { $0.hasPrefix("upsertLoggedSet:") })
    }

    func testFirstRunBootstrapsExistingSettingsAndExercisesOnce() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let settings = UserSettings(id: UUID(uuidString: "00000000-0000-0000-0000-000000003101")!)
        let bench = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000003102")!,
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest"
        )
        let squat = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000003103")!,
            name: "Squat",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Quads"
        )
        context.insert(settings)
        context.insert(bench)
        context.insert(squat)
        try context.save()

        let firstClient = FakeSyncClient()
        try await SyncCoordinator(client: firstClient).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        let state = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)
        XCTAssertTrue(state.hasBootstrappedSettingsExercises)
        XCTAssertEqual(firstClient.upsertedSettings.map(\.clientId), [settings.id.uuidString.lowercased()])
        XCTAssertEqual(
            Set(firstClient.upsertedExercises.map(\.clientId)),
            Set([bench.id.uuidString.lowercased(), squat.id.uuidString.lowercased()])
        )
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)

        let secondClient = FakeSyncClient()
        try await SyncCoordinator(client: secondClient).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertTrue(secondClient.upsertedSettings.isEmpty)
        XCTAssertTrue(secondClient.upsertedExercises.isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testFirstRunPullsRemoteDefaultsBeforeBootstrappingLocalDefaults() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let localSettingsID = UUID(uuidString: "00000000-0000-0000-0000-000000003201")!
        let remoteSettingsID = UUID(uuidString: "00000000-0000-0000-0000-000000003202")!
        let localBenchID = UUID(uuidString: "00000000-0000-0000-0000-000000003203")!
        let remoteBenchID = UUID(uuidString: "00000000-0000-0000-0000-000000003204")!
        let localSquatID = UUID(uuidString: "00000000-0000-0000-0000-000000003205")!
        let remoteSquatID = UUID(uuidString: "00000000-0000-0000-0000-000000003206")!

        let settings = UserSettings(id: localSettingsID)
        let bench = Exercise(
            id: localBenchID,
            seedIdentifier: "bench-press",
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            isSeeded: true
        )
        let squat = Exercise(
            id: localSquatID,
            seedIdentifier: "back-squat",
            name: "Back Squat",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Quads",
            isSeeded: true
        )
        context.insert(settings)
        context.insert(bench)
        context.insert(squat)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [
                    UserSettingsSyncRecord(
                        clientId: remoteSettingsID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 30,
                        weightUnitRaw: "kilograms",
                        defaultRestTimerSeconds: 120,
                        hasCompletedOnboarding: true
                    )
                ],
                exercises: [
                    ExerciseSyncRecord(
                        clientId: remoteBenchID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 31,
                        seedIdentifier: "bench-press",
                        name: "Remote Bench",
                        categoryRaw: "strength",
                        equipmentRaw: "barbell",
                        primaryMuscleRaw: "Chest",
                        primaryMuscleGroupRaw: "chest",
                        notes: "",
                        isArchived: false,
                        isSeeded: true
                    ),
                    ExerciseSyncRecord(
                        clientId: remoteSquatID.uuidString.lowercased(),
                        createdAt: 11,
                        updatedAt: 21,
                        deletedAt: nil,
                        serverUpdatedAt: 32,
                        seedIdentifier: "back-squat",
                        name: "Remote Squat",
                        categoryRaw: "strength",
                        equipmentRaw: "barbell",
                        primaryMuscleRaw: "Quads",
                        primaryMuscleGroupRaw: "quads",
                        notes: "",
                        isArchived: false,
                        isSeeded: true
                    )
                ],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 30, exercises: 32),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        let syncedSettings = try context.fetch(FetchDescriptor<UserSettings>())
        let syncedExercises = try context.fetch(FetchDescriptor<Exercise>())
        XCTAssertTrue(client.upsertedSettings.isEmpty)
        XCTAssertTrue(client.upsertedExercises.isEmpty)
        XCTAssertEqual(syncedSettings.map(\.id), [remoteSettingsID])
        XCTAssertEqual(syncedSettings.first?.weightUnitRaw, "kilograms")
        XCTAssertEqual(Set(syncedExercises.map(\.id)), Set([remoteBenchID, remoteSquatID]))
        XCTAssertEqual(Set(syncedExercises.map(\.name)), Set(["Remote Bench", "Remote Squat"]))
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testRunPullsFullWorkoutGraphAndRecoversInvalidSetNumbers() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let exerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006001")!
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000006002")!
        let loggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006003")!
        let setID = UUID(uuidString: "00000000-0000-0000-0000-000000006004")!
        let invalidSetID = UUID(uuidString: "00000000-0000-0000-0000-000000006005")!
        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [
                    ExerciseSyncRecord(
                        clientId: exerciseID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 30,
                        seedIdentifier: nil,
                        name: "Bench Press",
                        categoryRaw: "strength",
                        equipmentRaw: "barbell",
                        primaryMuscleRaw: "Chest",
                        primaryMuscleGroupRaw: "chest",
                        notes: "",
                        isArchived: false,
                        isSeeded: false
                    )
                ],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: sessionID.uuidString.lowercased(),
                        createdAt: 11,
                        updatedAt: 21,
                        deletedAt: nil,
                        serverUpdatedAt: 31,
                        title: "Push",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "Good",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    )
                ],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: loggedExerciseID.uuidString.lowercased(),
                        createdAt: 12,
                        updatedAt: 22,
                        deletedAt: nil,
                        serverUpdatedAt: 32,
                        sessionClientId: sessionID.uuidString.lowercased(),
                        exerciseClientId: exerciseID.uuidString.lowercased(),
                        orderIndex: 0,
                        exerciseSnapshotName: "Bench Press",
                        exerciseSnapshotEquipmentRaw: "barbell",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "chest",
                        hasSnapshotMetadata: true,
                        notes: "Paused",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [
                    LoggedSetSyncRecord(
                        clientId: setID.uuidString.lowercased(),
                        createdAt: 13,
                        updatedAt: 23,
                        deletedAt: nil,
                        serverUpdatedAt: 33,
                        loggedExerciseClientId: loggedExerciseID.uuidString.lowercased(),
                        orderIndex: 0,
                        weight: 185,
                        reps: 5,
                        rpe: 8,
                        kindRaw: "working",
                        isCompleted: true,
                        completedAt: 190,
                        notes: "",
                        healthLinkID: nil,
                        sourceLoggedSetID: nil
                    ),
                    LoggedSetSyncRecord(
                        clientId: invalidSetID.uuidString.lowercased(),
                        createdAt: 14,
                        updatedAt: 24,
                        deletedAt: nil,
                        serverUpdatedAt: 34,
                        loggedExerciseClientId: loggedExerciseID.uuidString.lowercased(),
                        orderIndex: 1,
                        weight: 10_001,
                        reps: 1_001,
                        rpe: 10.1,
                        kindRaw: "working",
                        isCompleted: true,
                        completedAt: 191,
                        notes: "",
                        healthLinkID: nil,
                        sourceLoggedSetID: nil
                    )
                ],
                cursors: SyncChangeCursors(
                    userSettings: 0,
                    exercises: 30,
                    workoutSessions: 31,
                    loggedExercises: 32,
                    loggedSets: 34
                ),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        let fetchRequest = try XCTUnwrap(client.fetchRequests.first)
        XCTAssertEqual(fetchRequest.cursors, SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 0, loggedExercises: 0, loggedSets: 0, workoutTemplates: 0))
        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let session = try XCTUnwrap(sessions.first { $0.id == sessionID })
        XCTAssertEqual(session.title, "Push")
        XCTAssertEqual(session.status, .completed)
        XCTAssertEqual(session.syncOwnerTokenIdentifier, owner)
        XCTAssertEqual(session.sortedLoggedExercises.count, 1)
        let loggedExercise = try XCTUnwrap(session.sortedLoggedExercises.first)
        XCTAssertEqual(loggedExercise.id, loggedExerciseID)
        XCTAssertEqual(loggedExercise.exercise?.id, exerciseID)
        XCTAssertEqual(loggedExercise.sortedSets.map(\.id), [setID, invalidSetID])
        XCTAssertEqual(loggedExercise.sortedSets.first?.weight, 185)
        let recoveredSet = try XCTUnwrap(loggedExercise.sortedSets.last)
        XCTAssertNil(recoveredSet.weight)
        XCTAssertNil(recoveredSet.reps)
        XCTAssertNil(recoveredSet.rpe)

        let state = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)
        XCTAssertEqual(state.exercisesCursor, 30)
        XCTAssertEqual(state.workoutSessionsCursor, 31)
        XCTAssertEqual(state.loggedExercisesCursor, 32)
        XCTAssertEqual(state.loggedSetsCursor, 34)
    }

    func testRunPullsWorkoutGraphWhenRemoteHasDuplicateSeedExercises() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        try SeedDataService.seedIfNeeded(context: context)

        let firstRemoteBenchID = UUID(uuidString: "00000000-0000-0000-0000-000000006101")!
        let secondRemoteBenchID = UUID(uuidString: "00000000-0000-0000-0000-000000006102")!
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000006103")!
        let loggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006104")!
        let setID = UUID(uuidString: "00000000-0000-0000-0000-000000006105")!
        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [
                    ExerciseSyncRecord(
                        clientId: firstRemoteBenchID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 30,
                        seedIdentifier: "bench-press",
                        name: "Bench Press",
                        categoryRaw: "strength",
                        equipmentRaw: "barbell",
                        primaryMuscleRaw: "Chest",
                        primaryMuscleGroupRaw: "chest",
                        notes: "",
                        isArchived: false,
                        isSeeded: true
                    ),
                    ExerciseSyncRecord(
                        clientId: secondRemoteBenchID.uuidString.lowercased(),
                        createdAt: 11,
                        updatedAt: 21,
                        deletedAt: nil,
                        serverUpdatedAt: 31,
                        seedIdentifier: "bench-press",
                        name: "Bench Press",
                        categoryRaw: "strength",
                        equipmentRaw: "barbell",
                        primaryMuscleRaw: "Chest",
                        primaryMuscleGroupRaw: "chest",
                        notes: "",
                        isArchived: false,
                        isSeeded: true
                    )
                ],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: sessionID.uuidString.lowercased(),
                        createdAt: 12,
                        updatedAt: 22,
                        deletedAt: nil,
                        serverUpdatedAt: 32,
                        title: "Push",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    )
                ],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: loggedExerciseID.uuidString.lowercased(),
                        createdAt: 13,
                        updatedAt: 23,
                        deletedAt: nil,
                        serverUpdatedAt: 33,
                        sessionClientId: sessionID.uuidString.lowercased(),
                        exerciseClientId: firstRemoteBenchID.uuidString.lowercased(),
                        orderIndex: 0,
                        exerciseSnapshotName: "Bench Press",
                        exerciseSnapshotEquipmentRaw: "barbell",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "chest",
                        hasSnapshotMetadata: true,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [
                    LoggedSetSyncRecord(
                        clientId: setID.uuidString.lowercased(),
                        createdAt: 14,
                        updatedAt: 24,
                        deletedAt: nil,
                        serverUpdatedAt: 34,
                        loggedExerciseClientId: loggedExerciseID.uuidString.lowercased(),
                        orderIndex: 0,
                        weight: 185,
                        reps: 5,
                        rpe: nil,
                        kindRaw: "working",
                        isCompleted: true,
                        completedAt: 190,
                        notes: "",
                        healthLinkID: nil,
                        sourceLoggedSetID: nil
                    )
                ],
                cursors: SyncChangeCursors(
                    userSettings: 0,
                    exercises: 31,
                    workoutSessions: 32,
                    loggedExercises: 33,
                    loggedSets: 34
                ),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        let result = try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertFalse(result.hasIncompleteRemotePull)
        let exercises = try context.fetch(FetchDescriptor<Exercise>())
        XCTAssertNotNil(exercises.first { $0.id == firstRemoteBenchID })
        XCTAssertNotNil(exercises.first { $0.id == secondRemoteBenchID })
        let loggedExercise = try XCTUnwrap(context.fetch(FetchDescriptor<LoggedExercise>()).first { $0.id == loggedExerciseID })
        XCTAssertEqual(loggedExercise.exercise?.id, firstRemoteBenchID)
        XCTAssertEqual(loggedExercise.sortedSets.map(\.id), [setID])
    }

    func testRunMergesOwnerlessDuplicateSeedExerciseIntoOwnerScopedSeedOnClaim() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"

        let canonicalID = UUID(uuidString: "00000000-0000-0000-0000-000000006201")!
        let canonical = Exercise(
            id: canonicalID,
            seedIdentifier: "back-squat",
            name: "Back Squat",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Quads",
            isSeeded: true,
            syncOwnerTokenIdentifier: owner
        )
        context.insert(canonical)

        let duplicateID = UUID(uuidString: "00000000-0000-0000-0000-000000006202")!
        let duplicate = Exercise(
            id: duplicateID,
            seedIdentifier: "back-squat",
            name: "Back Squat",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Quads",
            isSeeded: true
        )
        context.insert(duplicate)

        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000006203")!
        let loggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006204")!
        let setID = UUID(uuidString: "00000000-0000-0000-0000-000000006205")!
        let session = WorkoutSession(
            id: sessionID,
            title: "Signed Out Squats",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank
        )
        let loggedExercise = LoggedExercise(
            id: loggedExerciseID,
            orderIndex: 0,
            exercise: duplicate
        )
        let set = LoggedSet(
            id: setID,
            orderIndex: 0,
            weight: 225,
            reps: 5,
            isCompleted: true
        )
        loggedExercise.session = session
        set.loggedExercise = loggedExercise
        session.loggedExercises.append(loggedExercise)
        loggedExercise.sets.append(set)
        context.insert(session)
        context.insert(loggedExercise)
        context.insert(set)

        let recorder = SyncOutboxRecorder()
        try recorder.recordCreate(entityKind: .workoutSession, entityID: sessionID, ownerTokenIdentifier: nil, context: context, now: Date(timeIntervalSince1970: 201))
        try recorder.recordCreate(entityKind: .loggedExercise, entityID: loggedExerciseID, ownerTokenIdentifier: nil, context: context, now: Date(timeIntervalSince1970: 202))
        try recorder.recordCreate(entityKind: .loggedSet, entityID: setID, ownerTokenIdentifier: nil, context: context, now: Date(timeIntervalSince1970: 203))

        let state = SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        )
        context.insert(state)
        try context.save()

        let client = FakeSyncClient()
        let result = try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertFalse(result.hasIncompleteRemotePull)

        let mergedLoggedExercise = try XCTUnwrap(
            context.fetch(FetchDescriptor<LoggedExercise>()).first { $0.id == loggedExerciseID }
        )
        XCTAssertEqual(mergedLoggedExercise.exercise?.id, canonicalID)

        let exercises = try context.fetch(FetchDescriptor<Exercise>())
        XCTAssertNil(exercises.first { $0.id == duplicateID })
        XCTAssertNotNil(exercises.first { $0.id == canonicalID })

        let pushedLoggedExercise = try XCTUnwrap(client.upsertedLoggedExercises.first {
            $0.clientId == loggedExerciseID.uuidString.lowercased()
        })
        XCTAssertEqual(pushedLoggedExercise.exerciseClientId, canonicalID.uuidString.lowercased())
    }

    func testRunMergesSignedOutSeedExerciseEditsIntoOwnerScopedSeed() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"

        let canonicalID = UUID(uuidString: "00000000-0000-0000-0000-000000006301")!
        let canonical = Exercise(
            id: canonicalID,
            seedIdentifier: "back-squat",
            name: "Back Squat",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Quads",
            isSeeded: true,
            syncOwnerTokenIdentifier: owner,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        context.insert(canonical)

        let duplicateID = UUID(uuidString: "00000000-0000-0000-0000-000000006302")!
        let duplicate = Exercise(
            id: duplicateID,
            seedIdentifier: "back-squat",
            name: "Back Squat (Belt)",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Quads",
            notes: "Use lifting belt",
            isSeeded: true,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 500)
        )
        context.insert(duplicate)

        let recorder = SyncOutboxRecorder()
        try recorder.recordUpdate(entityKind: .exercise, entityID: duplicateID, ownerTokenIdentifier: nil, context: context, now: Date(timeIntervalSince1970: 500))

        let state = SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        )
        context.insert(state)
        try context.save()

        let client = FakeSyncClient()
        _ = try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        let exercises = try context.fetch(FetchDescriptor<Exercise>())
        XCTAssertNil(exercises.first { $0.id == duplicateID })
        let mergedCanonical = try XCTUnwrap(exercises.first { $0.id == canonicalID })
        XCTAssertEqual(mergedCanonical.name, "Back Squat (Belt)")
        XCTAssertEqual(mergedCanonical.notes, "Use lifting belt")

        let pushedExercise = try XCTUnwrap(client.upsertedExercises.first {
            $0.clientId == canonicalID.uuidString.lowercased()
        })
        XCTAssertEqual(pushedExercise.name, "Back Squat (Belt)")
    }

    func testRunKeepsCanonicalSeedFieldsWhenDuplicateIsOlder() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"

        let canonicalID = UUID(uuidString: "00000000-0000-0000-0000-000000006401")!
        let canonical = Exercise(
            id: canonicalID,
            seedIdentifier: "back-squat",
            name: "Back Squat (Owner)",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Quads",
            isSeeded: true,
            syncOwnerTokenIdentifier: owner,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 500)
        )
        context.insert(canonical)

        let duplicateID = UUID(uuidString: "00000000-0000-0000-0000-000000006402")!
        let duplicate = Exercise(
            id: duplicateID,
            seedIdentifier: "back-squat",
            name: "Back Squat (Stale)",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Quads",
            isSeeded: true,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 200)
        )
        context.insert(duplicate)

        let state = SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        )
        context.insert(state)
        try context.save()

        let client = FakeSyncClient()
        _ = try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        let exercises = try context.fetch(FetchDescriptor<Exercise>())
        XCTAssertNil(exercises.first { $0.id == duplicateID })
        let mergedCanonical = try XCTUnwrap(exercises.first { $0.id == canonicalID })
        XCTAssertEqual(mergedCanonical.name, "Back Squat (Owner)")
    }

    func testRunPreservesCanonicalSeedFieldsForUneditedNewerDuplicate() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"

        let canonicalID = UUID(uuidString: "00000000-0000-0000-0000-000000006501")!
        let canonical = Exercise(
            id: canonicalID,
            seedIdentifier: "calf-raise",
            name: "Standing Calf Raise",
            category: .strength,
            equipment: .machine,
            primaryMuscle: "Calves",
            notes: "Pause at the top",
            isSeeded: true,
            syncOwnerTokenIdentifier: owner,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        context.insert(canonical)

        let duplicateID = UUID(uuidString: "00000000-0000-0000-0000-000000006502")!
        let duplicate = Exercise(
            id: duplicateID,
            seedIdentifier: "calf-raise",
            name: "Calf Raise",
            category: .strength,
            equipment: .machine,
            primaryMuscle: "Calves",
            isSeeded: true,
            createdAt: Date(timeIntervalSince1970: 500),
            updatedAt: Date(timeIntervalSince1970: 500)
        )
        context.insert(duplicate)

        let state = SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        )
        context.insert(state)
        try context.save()

        let client = FakeSyncClient()
        _ = try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        let exercises = try context.fetch(FetchDescriptor<Exercise>())
        XCTAssertNil(exercises.first { $0.id == duplicateID })
        let mergedCanonical = try XCTUnwrap(exercises.first { $0.id == canonicalID })
        XCTAssertEqual(mergedCanonical.name, "Standing Calf Raise")
        XCTAssertEqual(mergedCanonical.notes, "Pause at the top")
    }

    func testPullCascadesRemoteWorkoutSessionTombstoneToLocalChildren() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let deletedAt = Date(timeIntervalSince1970: 300)
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000006051")!
        let loggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006052")!
        let setID = UUID(uuidString: "00000000-0000-0000-0000-000000006053")!

        let state = SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        )
        let session = WorkoutSession(
            id: sessionID,
            title: "Remote Deleted",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 200),
            syncOwnerTokenIdentifier: owner
        )
        let loggedExercise = LoggedExercise(
            id: loggedExerciseID,
            orderIndex: 0,
            exerciseSnapshotName: "Bench Press",
            createdAt: Date(timeIntervalSince1970: 110),
            updatedAt: Date(timeIntervalSince1970: 200)
        )
        let set = LoggedSet(
            id: setID,
            orderIndex: 0,
            weight: 185,
            reps: 5,
            kind: .working,
            isCompleted: true,
            createdAt: Date(timeIntervalSince1970: 120),
            updatedAt: Date(timeIntervalSince1970: 200)
        )
        loggedExercise.session = session
        set.loggedExercise = loggedExercise
        session.loggedExercises.append(loggedExercise)
        loggedExercise.sets.append(set)
        context.insert(state)
        context.insert(session)
        context.insert(loggedExercise)
        context.insert(set)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: sessionID.uuidString.lowercased(),
                        createdAt: 100,
                        updatedAt: 300,
                        deletedAt: 300,
                        serverUpdatedAt: 400,
                        title: "Remote Deleted",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    )
                ],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 400),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(session.deletedAt, deletedAt)
        XCTAssertEqual(loggedExercise.deletedAt, deletedAt)
        XCTAssertEqual(set.deletedAt, deletedAt)
        XCTAssertTrue(session.sortedLoggedExercises.isEmpty)
        XCTAssertTrue(loggedExercise.sortedSets.isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testBootstrappedRunPullsRemoteParentTombstoneBeforePushingChildUpdates() async throws {
        struct ActiveChildPushError: LocalizedError {
            var errorDescription: String? { "Cannot upsert active child without parent." }
        }

        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let deletedAt = Date(timeIntervalSince1970: 300)
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000006071")!
        let loggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006072")!
        let setID = UUID(uuidString: "00000000-0000-0000-0000-000000006073")!

        let state = SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        )
        let session = WorkoutSession(
            id: sessionID,
            title: "Remote Deleted",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 200),
            syncOwnerTokenIdentifier: owner
        )
        let loggedExercise = LoggedExercise(
            id: loggedExerciseID,
            orderIndex: 0,
            exerciseSnapshotName: "Bench Press",
            createdAt: Date(timeIntervalSince1970: 110),
            updatedAt: Date(timeIntervalSince1970: 250)
        )
        let set = LoggedSet(
            id: setID,
            orderIndex: 0,
            weight: 185,
            reps: 5,
            kind: .working,
            isCompleted: true,
            createdAt: Date(timeIntervalSince1970: 120),
            updatedAt: Date(timeIntervalSince1970: 260)
        )
        loggedExercise.session = session
        set.loggedExercise = loggedExercise
        session.loggedExercises.append(loggedExercise)
        loggedExercise.sets.append(set)
        context.insert(state)
        context.insert(session)
        context.insert(loggedExercise)
        context.insert(set)

        let recorder = SyncOutboxRecorder()
        try recorder.recordUpdate(
            entityKind: .loggedExercise,
            entityID: loggedExercise.id,
            ownerTokenIdentifier: owner,
            context: context,
            now: Date(timeIntervalSince1970: 250)
        )
        try recorder.recordUpdate(
            entityKind: .loggedSet,
            entityID: set.id,
            ownerTokenIdentifier: owner,
            context: context,
            now: Date(timeIntervalSince1970: 260)
        )
        try context.save()

        let client = FakeSyncClient()
        client.onUpsertLoggedExercise = { record in
            if record.deletedAt == nil {
                throw ActiveChildPushError()
            }
        }
        client.onUpsertLoggedSet = { record in
            if record.deletedAt == nil {
                throw ActiveChildPushError()
            }
        }
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: sessionID.uuidString.lowercased(),
                        createdAt: 100,
                        updatedAt: 300,
                        deletedAt: 300,
                        serverUpdatedAt: 400,
                        title: "Remote Deleted",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    )
                ],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 400),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 400),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        let result = try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)
        let entries = try context.fetch(FetchDescriptor<SyncOutboxEntry>())

        XCTAssertFalse(result.hasIncompleteRemotePull)
        XCTAssertEqual(client.fetchRequests.first?.cursors.workoutSessions, 0)
        XCTAssertEqual(session.deletedAt, deletedAt)
        XCTAssertEqual(loggedExercise.deletedAt, deletedAt)
        XCTAssertEqual(set.deletedAt, deletedAt)
        XCTAssertEqual(client.upsertedLoggedExercises.map(\.deletedAt), [deletedAt.timeIntervalSince1970])
        XCTAssertEqual(client.upsertedLoggedSets.map(\.deletedAt), [deletedAt.timeIntervalSince1970])
        XCTAssertTrue(entries.isEmpty)
    }

    func testPullDefersLoggedExerciseUntilReferencedExerciseExists() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let exerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006201")!
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000006202")!
        let loggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006203")!
        let state = SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        )
        context.insert(state)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: sessionID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 31,
                        title: "Push",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    )
                ],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: loggedExerciseID.uuidString.lowercased(),
                        createdAt: 11,
                        updatedAt: 21,
                        deletedAt: nil,
                        serverUpdatedAt: 32,
                        sessionClientId: sessionID.uuidString.lowercased(),
                        exerciseClientId: exerciseID.uuidString.lowercased(),
                        orderIndex: 0,
                        exerciseSnapshotName: "Bench Press",
                        exerciseSnapshotEquipmentRaw: "barbell",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "chest",
                        hasSnapshotMetadata: true,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 31, loggedExercises: 32),
                hasMore: SyncHasMore(userSettings: false, exercises: true)
            ),
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [
                    ExerciseSyncRecord(
                        clientId: exerciseID.uuidString.lowercased(),
                        createdAt: 9,
                        updatedAt: 19,
                        deletedAt: nil,
                        serverUpdatedAt: 30,
                        seedIdentifier: nil,
                        name: "Bench Press",
                        categoryRaw: "strength",
                        equipmentRaw: "barbell",
                        primaryMuscleRaw: "Chest",
                        primaryMuscleGroupRaw: "chest",
                        notes: "",
                        isArchived: false,
                        isSeeded: false
                    )
                ],
                workoutSessions: [],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: loggedExerciseID.uuidString.lowercased(),
                        createdAt: 11,
                        updatedAt: 21,
                        deletedAt: nil,
                        serverUpdatedAt: 32,
                        sessionClientId: sessionID.uuidString.lowercased(),
                        exerciseClientId: exerciseID.uuidString.lowercased(),
                        orderIndex: 0,
                        exerciseSnapshotName: "Bench Press",
                        exerciseSnapshotEquipmentRaw: "barbell",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "chest",
                        hasSnapshotMetadata: true,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 30, workoutSessions: 31, loggedExercises: 32),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        let loggedExercise = try XCTUnwrap(context.fetch(FetchDescriptor<LoggedExercise>()).first)
        XCTAssertEqual(client.fetchRequests.map(\.cursors.exercises), [0, 0])
        XCTAssertEqual(client.fetchRequests.map(\.cursors.loggedExercises), [0, 0])
        XCTAssertEqual(state.workoutSessionsCursor, 31)
        XCTAssertEqual(loggedExercise.id, loggedExerciseID)
        XCTAssertEqual(loggedExercise.exercise?.id, exerciseID)
        XCTAssertEqual(state.exercisesCursor, 30)
        XCTAssertEqual(state.loggedExercisesCursor, 32)
    }

    func testPullImportsLoggedExerciseWhenReferencedExerciseIsTombstoned() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let exerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006251")!
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000006252")!
        let loggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006253")!
        let state = SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        )
        context.insert(state)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [
                    ExerciseSyncRecord(
                        clientId: exerciseID.uuidString.lowercased(),
                        createdAt: 9,
                        updatedAt: 19,
                        deletedAt: 29,
                        serverUpdatedAt: 30,
                        seedIdentifier: nil,
                        name: "Deleted Bench",
                        categoryRaw: "strength",
                        equipmentRaw: "barbell",
                        primaryMuscleRaw: "Chest",
                        primaryMuscleGroupRaw: "chest",
                        notes: "",
                        isArchived: false,
                        isSeeded: false
                    )
                ],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: sessionID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 31,
                        title: "Push",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    )
                ],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: loggedExerciseID.uuidString.lowercased(),
                        createdAt: 11,
                        updatedAt: 21,
                        deletedAt: nil,
                        serverUpdatedAt: 32,
                        sessionClientId: sessionID.uuidString.lowercased(),
                        exerciseClientId: exerciseID.uuidString.lowercased(),
                        orderIndex: 0,
                        exerciseSnapshotName: "Bench Press",
                        exerciseSnapshotEquipmentRaw: "barbell",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "chest",
                        hasSnapshotMetadata: true,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 30, workoutSessions: 31, loggedExercises: 32),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        let exercise = try XCTUnwrap(context.fetch(FetchDescriptor<Exercise>()).first)
        let loggedExercise = try XCTUnwrap(context.fetch(FetchDescriptor<LoggedExercise>()).first)
        XCTAssertEqual(exercise.id, exerciseID)
        XCTAssertEqual(exercise.deletedAt, Date(timeIntervalSince1970: 29))
        XCTAssertEqual(loggedExercise.id, loggedExerciseID)
        XCTAssertEqual(loggedExercise.exercise?.id, exerciseID)
        XCTAssertEqual(loggedExercise.exerciseSnapshotName, "Bench Press")
        XCTAssertEqual(state.exercisesCursor, 30)
        XCTAssertEqual(state.loggedExercisesCursor, 32)
    }

    func testRunPushesLoggedExerciseKeepingReferenceToPulledExerciseTombstone() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let exerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006271")!
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000006272")!
        let loggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006273")!
        let state = SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        )
        let exercise = Exercise(
            id: exerciseID,
            name: "Deleted Bench",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .chest,
            syncOwnerTokenIdentifier: owner,
            createdAt: Date(timeIntervalSince1970: 9),
            updatedAt: Date(timeIntervalSince1970: 19)
        )
        let session = WorkoutSession(
            id: sessionID,
            title: "Offline Push",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank,
            createdAt: Date(timeIntervalSince1970: 10),
            updatedAt: Date(timeIntervalSince1970: 20),
            syncOwnerTokenIdentifier: owner
        )
        let loggedExercise = LoggedExercise(
            id: loggedExerciseID,
            orderIndex: 0,
            exercise: exercise,
            exerciseSnapshotName: "Bench Press",
            exerciseSnapshotEquipmentRaw: "barbell",
            exerciseSnapshotPrimaryMuscleGroupRaw: "chest",
            createdAt: Date(timeIntervalSince1970: 11),
            updatedAt: Date(timeIntervalSince1970: 21)
        )
        loggedExercise.session = session
        session.loggedExercises.append(loggedExercise)
        context.insert(state)
        context.insert(exercise)
        context.insert(session)
        context.insert(loggedExercise)
        try SyncOutboxRecorder().recordCreate(
            entityKind: .loggedExercise,
            entityID: loggedExercise.id,
            ownerTokenIdentifier: owner,
            context: context,
            now: Date(timeIntervalSince1970: 300)
        )
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [
                    ExerciseSyncRecord(
                        clientId: exerciseID.uuidString.lowercased(),
                        createdAt: 9,
                        updatedAt: 29,
                        deletedAt: 29,
                        serverUpdatedAt: 30,
                        seedIdentifier: nil,
                        name: "Deleted Bench",
                        categoryRaw: "strength",
                        equipmentRaw: "barbell",
                        primaryMuscleRaw: "Chest",
                        primaryMuscleGroupRaw: "chest",
                        notes: "",
                        isArchived: false,
                        isSeeded: false
                    )
                ],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 30, workoutSessions: 0, loggedExercises: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        let result = try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertTrue(result.didPush)
        XCTAssertEqual(exercise.deletedAt, Date(timeIntervalSince1970: 29))
        XCTAssertEqual(client.upsertedLoggedExercises.count, 1)
        XCTAssertEqual(client.upsertedLoggedExercises.first?.exerciseClientId, exerciseID.uuidString.lowercased())
        XCTAssertEqual(client.upsertedLoggedExercises.first?.exerciseSnapshotName, "Bench Press")
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testPullAdvancesLoggedExerciseCursorForTombstoneWhenSessionIsMissing() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let missingTombstoneID = UUID(uuidString: "00000000-0000-0000-0000-000000006303")!
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000006312")!
        let loggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006313")!
        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: missingTombstoneID.uuidString.lowercased(),
                        createdAt: 1,
                        updatedAt: 2,
                        deletedAt: 3,
                        serverUpdatedAt: 60,
                        sessionClientId: "00000000-0000-0000-0000-000000006302",
                        exerciseClientId: nil,
                        orderIndex: 0,
                        exerciseSnapshotName: "",
                        exerciseSnapshotEquipmentRaw: "none",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "other",
                        hasSnapshotMetadata: false,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 0, loggedExercises: 60, loggedSets: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false, loggedExercises: true)
            ),
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: sessionID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 70,
                        title: "Pull",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    )
                ],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: loggedExerciseID.uuidString.lowercased(),
                        createdAt: 11,
                        updatedAt: 21,
                        deletedAt: nil,
                        serverUpdatedAt: 80,
                        sessionClientId: sessionID.uuidString.lowercased(),
                        exerciseClientId: nil,
                        orderIndex: 0,
                        exerciseSnapshotName: "Lat Pulldown",
                        exerciseSnapshotEquipmentRaw: "cable",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "back",
                        hasSnapshotMetadata: true,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 70, loggedExercises: 80, loggedSets: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        let state = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)
        let loggedExercises = try context.fetch(FetchDescriptor<LoggedExercise>())
        XCTAssertEqual(client.fetchRequests.map(\.cursors.loggedExercises), [0, 60])
        XCTAssertEqual(state.workoutSessionsCursor, 70)
        XCTAssertEqual(state.loggedExercisesCursor, 80)
        XCTAssertNil(loggedExercises.first { $0.id == missingTombstoneID })
        XCTAssertNotNil(loggedExercises.first { $0.id == loggedExerciseID })
    }

    func testPullAdvancesLoggedSetCursorForTombstoneWhenLoggedExerciseIsMissing() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let missingTombstoneID = UUID(uuidString: "00000000-0000-0000-0000-000000006404")!
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000006412")!
        let loggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006413")!
        let setID = UUID(uuidString: "00000000-0000-0000-0000-000000006414")!
        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [
                    LoggedSetSyncRecord(
                        clientId: missingTombstoneID.uuidString.lowercased(),
                        createdAt: 1,
                        updatedAt: 2,
                        deletedAt: 3,
                        serverUpdatedAt: 60,
                        loggedExerciseClientId: "00000000-0000-0000-0000-000000006403",
                        orderIndex: 0,
                        weight: nil,
                        reps: nil,
                        rpe: nil,
                        kindRaw: "working",
                        isCompleted: false,
                        completedAt: nil,
                        notes: "",
                        healthLinkID: nil,
                        sourceLoggedSetID: nil
                    )
                ],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 0, loggedExercises: 0, loggedSets: 60),
                hasMore: SyncHasMore(userSettings: false, exercises: false, loggedSets: true)
            ),
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: sessionID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 70,
                        title: "Legs",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    )
                ],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: loggedExerciseID.uuidString.lowercased(),
                        createdAt: 11,
                        updatedAt: 21,
                        deletedAt: nil,
                        serverUpdatedAt: 80,
                        sessionClientId: sessionID.uuidString.lowercased(),
                        exerciseClientId: nil,
                        orderIndex: 0,
                        exerciseSnapshotName: "Squat",
                        exerciseSnapshotEquipmentRaw: "barbell",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "legs",
                        hasSnapshotMetadata: true,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [
                    LoggedSetSyncRecord(
                        clientId: setID.uuidString.lowercased(),
                        createdAt: 12,
                        updatedAt: 22,
                        deletedAt: nil,
                        serverUpdatedAt: 90,
                        loggedExerciseClientId: loggedExerciseID.uuidString.lowercased(),
                        orderIndex: 0,
                        weight: 225,
                        reps: 5,
                        rpe: nil,
                        kindRaw: "working",
                        isCompleted: true,
                        completedAt: nil,
                        notes: "",
                        healthLinkID: nil,
                        sourceLoggedSetID: nil
                    )
                ],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 70, loggedExercises: 80, loggedSets: 90),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        let state = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)
        let sets = try context.fetch(FetchDescriptor<LoggedSet>())
        XCTAssertEqual(client.fetchRequests.map(\.cursors.loggedSets), [0, 60])
        XCTAssertEqual(state.loggedExercisesCursor, 80)
        XCTAssertEqual(state.loggedSetsCursor, 90)
        XCTAssertNil(sets.first { $0.id == missingTombstoneID })
        XCTAssertNotNil(sets.first { $0.id == setID })
    }

    func testPullSkipsOrphanLoggedExerciseWhenSessionStreamIsExhaustedAndContinuesPagination() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let orphanLoggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006501")!
        let missingSessionID = UUID(uuidString: "00000000-0000-0000-0000-000000006502")!
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000006512")!
        let loggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006513")!
        let setID = UUID(uuidString: "00000000-0000-0000-0000-000000006514")!
        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: orphanLoggedExerciseID.uuidString.lowercased(),
                        createdAt: 1,
                        updatedAt: 2,
                        deletedAt: nil,
                        serverUpdatedAt: 50,
                        sessionClientId: missingSessionID.uuidString.lowercased(),
                        exerciseClientId: nil,
                        orderIndex: 0,
                        exerciseSnapshotName: "Standing Calf Raise",
                        exerciseSnapshotEquipmentRaw: "machine",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "legs",
                        hasSnapshotMetadata: true,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 0, loggedExercises: 50, loggedSets: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false, loggedExercises: true)
            ),
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: sessionID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 70,
                        title: "Later Valid Workout",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    )
                ],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: loggedExerciseID.uuidString.lowercased(),
                        createdAt: 11,
                        updatedAt: 21,
                        deletedAt: nil,
                        serverUpdatedAt: 80,
                        sessionClientId: sessionID.uuidString.lowercased(),
                        exerciseClientId: nil,
                        orderIndex: 0,
                        exerciseSnapshotName: "Ab Wheel Rollout",
                        exerciseSnapshotEquipmentRaw: "bodyweight",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "core",
                        hasSnapshotMetadata: true,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [
                    LoggedSetSyncRecord(
                        clientId: setID.uuidString.lowercased(),
                        createdAt: 12,
                        updatedAt: 22,
                        deletedAt: nil,
                        serverUpdatedAt: 90,
                        loggedExerciseClientId: loggedExerciseID.uuidString.lowercased(),
                        orderIndex: 0,
                        weight: nil,
                        reps: 12,
                        rpe: nil,
                        kindRaw: "working",
                        isCompleted: true,
                        completedAt: nil,
                        notes: "",
                        healthLinkID: nil,
                        sourceLoggedSetID: nil
                    )
                ],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 70, loggedExercises: 80, loggedSets: 90),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        let state = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)
        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let loggedExercises = try context.fetch(FetchDescriptor<LoggedExercise>())
        let sets = try context.fetch(FetchDescriptor<LoggedSet>())
        XCTAssertEqual(client.fetchRequests.map(\.cursors.loggedExercises), [0, 50])
        XCTAssertEqual(state.workoutSessionsCursor, 70)
        XCTAssertEqual(state.loggedExercisesCursor, 0)
        XCTAssertEqual(state.loggedSetsCursor, 90)
        XCTAssertNil(loggedExercises.first { $0.id == orphanLoggedExerciseID })
        XCTAssertNotNil(sessions.first { $0.id == sessionID })
        XCTAssertNotNil(loggedExercises.first { $0.id == loggedExerciseID })
        XCTAssertNotNil(sets.first { $0.id == setID })
    }

    func testSkippedOrphanLoggedExerciseRemainsRetryableWhenParentArrivesLater() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let loggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006521")!
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000006522")!
        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: loggedExerciseID.uuidString.lowercased(),
                        createdAt: 1,
                        updatedAt: 2,
                        deletedAt: nil,
                        serverUpdatedAt: 50,
                        sessionClientId: sessionID.uuidString.lowercased(),
                        exerciseClientId: nil,
                        orderIndex: 0,
                        exerciseSnapshotName: "Standing Calf Raise",
                        exerciseSnapshotEquipmentRaw: "machine",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "legs",
                        hasSnapshotMetadata: true,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 0, loggedExercises: 50, loggedSets: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: sessionID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 70,
                        title: "Recovered Parent",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    )
                ],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: loggedExerciseID.uuidString.lowercased(),
                        createdAt: 1,
                        updatedAt: 2,
                        deletedAt: nil,
                        serverUpdatedAt: 50,
                        sessionClientId: sessionID.uuidString.lowercased(),
                        exerciseClientId: nil,
                        orderIndex: 0,
                        exerciseSnapshotName: "Standing Calf Raise",
                        exerciseSnapshotEquipmentRaw: "machine",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "legs",
                        hasSnapshotMetadata: true,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 70, loggedExercises: 50, loggedSets: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
        ]

        let coordinator = SyncCoordinator(client: client)
        let firstResult = try await coordinator.run(ownerTokenIdentifier: owner, context: context)
        let stateAfterFirstRun = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)
        XCTAssertTrue(firstResult.hasIncompleteRemotePull)
        XCTAssertEqual(stateAfterFirstRun.loggedExercisesCursor, 0)

        let secondResult = try await coordinator.run(ownerTokenIdentifier: owner, context: context)

        let stateAfterSecondRun = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)
        let loggedExercises = try context.fetch(FetchDescriptor<LoggedExercise>())
        XCTAssertFalse(secondResult.hasIncompleteRemotePull)
        XCTAssertEqual(client.fetchRequests.map(\.cursors.loggedExercises), [0, 0])
        XCTAssertEqual(stateAfterSecondRun.loggedExercisesCursor, 50)
        XCTAssertNotNil(loggedExercises.first { $0.id == loggedExerciseID })
    }

    func testPullDefersLoggedSetUntilParentLoggedExerciseExists() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000006202")!
        let loggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006203")!
        let setID = UUID(uuidString: "00000000-0000-0000-0000-000000006204")!
        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [
                    LoggedSetSyncRecord(
                        clientId: setID.uuidString.lowercased(),
                        createdAt: 1,
                        updatedAt: 2,
                        deletedAt: nil,
                        serverUpdatedAt: 50,
                        loggedExerciseClientId: loggedExerciseID.uuidString.lowercased(),
                        orderIndex: 0,
                        weight: 100,
                        reps: 5,
                        rpe: nil,
                        kindRaw: "working",
                        isCompleted: true,
                        completedAt: nil,
                        notes: "",
                        healthLinkID: nil,
                        sourceLoggedSetID: nil
                    )
                ],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 0, loggedExercises: 0, loggedSets: 50),
                hasMore: SyncHasMore(userSettings: false, exercises: false, loggedExercises: true)
            ),
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: sessionID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 30,
                        title: "Push",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    )
                ],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: loggedExerciseID.uuidString.lowercased(),
                        createdAt: 11,
                        updatedAt: 21,
                        deletedAt: nil,
                        serverUpdatedAt: 40,
                        sessionClientId: sessionID.uuidString.lowercased(),
                        exerciseClientId: nil,
                        orderIndex: 0,
                        exerciseSnapshotName: "Bench Press",
                        exerciseSnapshotEquipmentRaw: "barbell",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "chest",
                        hasSnapshotMetadata: true,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [
                    LoggedSetSyncRecord(
                        clientId: setID.uuidString.lowercased(),
                        createdAt: 1,
                        updatedAt: 2,
                        deletedAt: nil,
                        serverUpdatedAt: 50,
                        loggedExerciseClientId: loggedExerciseID.uuidString.lowercased(),
                        orderIndex: 0,
                        weight: 100,
                        reps: 5,
                        rpe: nil,
                        kindRaw: "working",
                        isCompleted: true,
                        completedAt: nil,
                        notes: "",
                        healthLinkID: nil,
                        sourceLoggedSetID: nil
                    )
                ],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 30, loggedExercises: 40, loggedSets: 50),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        let state = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)
        XCTAssertEqual(client.fetchRequests.map(\.cursors.loggedSets), [0, 0])
        XCTAssertEqual(state.loggedSetsCursor, 50)
        XCTAssertNotNil(try context.fetch(FetchDescriptor<LoggedSet>()).first { $0.id == setID })
    }

    func testSkippedOrphanLoggedSetRemainsRetryableWhenParentArrivesLater() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000006531")!
        let loggedExerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000006532")!
        let setID = UUID(uuidString: "00000000-0000-0000-0000-000000006533")!
        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [
                    LoggedSetSyncRecord(
                        clientId: setID.uuidString.lowercased(),
                        createdAt: 1,
                        updatedAt: 2,
                        deletedAt: nil,
                        serverUpdatedAt: 60,
                        loggedExerciseClientId: loggedExerciseID.uuidString.lowercased(),
                        orderIndex: 0,
                        weight: 100,
                        reps: 10,
                        rpe: nil,
                        kindRaw: "working",
                        isCompleted: true,
                        completedAt: nil,
                        notes: "",
                        healthLinkID: nil,
                        sourceLoggedSetID: nil
                    )
                ],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 0, loggedExercises: 0, loggedSets: 60),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: sessionID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 70,
                        title: "Recovered Parent",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    )
                ],
                loggedExercises: [
                    LoggedExerciseSyncRecord(
                        clientId: loggedExerciseID.uuidString.lowercased(),
                        createdAt: 11,
                        updatedAt: 21,
                        deletedAt: nil,
                        serverUpdatedAt: 80,
                        sessionClientId: sessionID.uuidString.lowercased(),
                        exerciseClientId: nil,
                        orderIndex: 0,
                        exerciseSnapshotName: "Bench Press",
                        exerciseSnapshotEquipmentRaw: "barbell",
                        exerciseSnapshotPrimaryMuscleGroupRaw: "chest",
                        hasSnapshotMetadata: true,
                        notes: "",
                        referenceNotes: nil,
                        sourceLoggedExerciseID: nil
                    )
                ],
                loggedSets: [
                    LoggedSetSyncRecord(
                        clientId: setID.uuidString.lowercased(),
                        createdAt: 1,
                        updatedAt: 2,
                        deletedAt: nil,
                        serverUpdatedAt: 60,
                        loggedExerciseClientId: loggedExerciseID.uuidString.lowercased(),
                        orderIndex: 0,
                        weight: 100,
                        reps: 10,
                        rpe: nil,
                        kindRaw: "working",
                        isCompleted: true,
                        completedAt: nil,
                        notes: "",
                        healthLinkID: nil,
                        sourceLoggedSetID: nil
                    )
                ],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 70, loggedExercises: 80, loggedSets: 60),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
        ]

        let coordinator = SyncCoordinator(client: client)
        let firstResult = try await coordinator.run(ownerTokenIdentifier: owner, context: context)
        let stateAfterFirstRun = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)
        XCTAssertTrue(firstResult.hasIncompleteRemotePull)
        XCTAssertEqual(stateAfterFirstRun.loggedSetsCursor, 0)
        XCTAssertTrue(try context.fetch(FetchDescriptor<LoggedSet>()).isEmpty)

        let secondResult = try await coordinator.run(ownerTokenIdentifier: owner, context: context)

        let stateAfterSecondRun = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)
        let sets = try context.fetch(FetchDescriptor<LoggedSet>())
        XCTAssertFalse(secondResult.hasIncompleteRemotePull)
        XCTAssertEqual(client.fetchRequests.map(\.cursors.loggedSets), [0, 0])
        XCTAssertEqual(stateAfterSecondRun.loggedSetsCursor, 60)
        XCTAssertNotNil(sets.first { $0.id == setID })
    }

    func testFirstRunAdoptsOwnerScopedDefaultsBeforeBootstrapping() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let ownerTokenIdentifier = "issuer|owner_b"
        let localSettingsID = UUID(uuidString: "00000000-0000-0000-0000-000000003221")!
        let remoteSettingsID = UUID(uuidString: "00000000-0000-0000-0000-000000003222")!
        let localBenchID = UUID(uuidString: "00000000-0000-0000-0000-000000003223")!
        let remoteBenchID = UUID(uuidString: "00000000-0000-0000-0000-000000003224")!

        let settings = UserSettings(id: localSettingsID, syncOwnerTokenIdentifier: ownerTokenIdentifier)
        let bench = Exercise(
            id: localBenchID,
            seedIdentifier: "bench-press",
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            isSeeded: true,
            syncOwnerTokenIdentifier: ownerTokenIdentifier
        )
        context.insert(settings)
        context.insert(bench)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [
                    UserSettingsSyncRecord(
                        clientId: remoteSettingsID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 30,
                        weightUnitRaw: "kilograms",
                        defaultRestTimerSeconds: 120,
                        hasCompletedOnboarding: true
                    )
                ],
                exercises: [
                    ExerciseSyncRecord(
                        clientId: remoteBenchID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 31,
                        seedIdentifier: "bench-press",
                        name: "Remote Bench",
                        categoryRaw: "strength",
                        equipmentRaw: "barbell",
                        primaryMuscleRaw: "Chest",
                        primaryMuscleGroupRaw: "chest",
                        notes: "",
                        isArchived: false,
                        isSeeded: true
                    )
                ],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 30, exercises: 31),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: ownerTokenIdentifier, context: context)

        let syncedSettings = try context.fetch(FetchDescriptor<UserSettings>())
        let syncedExercises = try context.fetch(FetchDescriptor<Exercise>())
        XCTAssertTrue(client.upsertedSettings.isEmpty)
        XCTAssertTrue(client.upsertedExercises.isEmpty)
        XCTAssertEqual(syncedSettings.map(\.id), [remoteSettingsID])
        XCTAssertEqual(syncedSettings.first?.weightUnitRaw, "kilograms")
        XCTAssertEqual(syncedExercises.map(\.id), [remoteBenchID])
        XCTAssertEqual(syncedExercises.first?.name, "Remote Bench")
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testFirstRunAdoptsRemoteSeedTombstoneBeforeBootstrappingLocalSeed() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let localBenchID = UUID(uuidString: "00000000-0000-0000-0000-000000003207")!
        let remoteBenchID = UUID(uuidString: "00000000-0000-0000-0000-000000003208")!

        let bench = Exercise(
            id: localBenchID,
            seedIdentifier: "bench-press",
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            isSeeded: true
        )
        context.insert(bench)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [
                    ExerciseSyncRecord(
                        clientId: remoteBenchID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: 25,
                        serverUpdatedAt: 31,
                        seedIdentifier: "bench-press",
                        name: "Bench Press",
                        categoryRaw: "strength",
                        equipmentRaw: "barbell",
                        primaryMuscleRaw: "Chest",
                        primaryMuscleGroupRaw: "chest",
                        notes: "",
                        isArchived: false,
                        isSeeded: true
                    )
                ],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 31),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        let syncedExercises = try context.fetch(FetchDescriptor<Exercise>())
        let syncedExercise = try XCTUnwrap(syncedExercises.first)
        XCTAssertEqual(syncedExercises.count, 1)
        XCTAssertEqual(syncedExercise.id, remoteBenchID)
        XCTAssertEqual(syncedExercise.syncOwnerTokenIdentifier, "issuer|owner_a")
        XCTAssertEqual(syncedExercise.deletedAt, Date(timeIntervalSince1970: 25))
        XCTAssertTrue(client.upsertedExercises.isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testFirstRunRetargetsDeletedLocalSeedToPulledRemoteSeed() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let localBenchID = UUID(uuidString: "00000000-0000-0000-0000-000000003209")!
        let remoteBenchID = UUID(uuidString: "00000000-0000-0000-0000-000000003210")!
        let deletedAt = Date(timeIntervalSince1970: 200)

        let bench = Exercise(
            id: localBenchID,
            seedIdentifier: "bench-press",
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            isSeeded: true,
            updatedAt: deletedAt,
            deletedAt: deletedAt
        )
        context.insert(bench)
        try SyncOutboxRecorder().recordDelete(
            entityKind: .exercise,
            entityID: localBenchID,
            ownerTokenIdentifier: nil,
            context: context,
            now: deletedAt
        )
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [
                    ExerciseSyncRecord(
                        clientId: remoteBenchID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 31,
                        seedIdentifier: "bench-press",
                        name: "Remote Bench",
                        categoryRaw: "strength",
                        equipmentRaw: "barbell",
                        primaryMuscleRaw: "Chest",
                        primaryMuscleGroupRaw: "chest",
                        notes: "",
                        isArchived: false,
                        isSeeded: true
                    )
                ],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 31),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        let syncedExercises = try context.fetch(FetchDescriptor<Exercise>())
        let syncedExercise = try XCTUnwrap(syncedExercises.first)
        XCTAssertEqual(syncedExercises.count, 1)
        XCTAssertEqual(syncedExercise.id, remoteBenchID)
        XCTAssertEqual(syncedExercise.syncOwnerTokenIdentifier, "issuer|owner_a")
        XCTAssertEqual(syncedExercise.deletedAt, deletedAt)
        XCTAssertTrue(client.upsertedExercises.isEmpty)
        XCTAssertEqual(client.tombstones.count, 1)
        XCTAssertEqual(client.tombstones.first?.0, .exercise)
        XCTAssertEqual(client.tombstones.first?.1, remoteBenchID)
        XCTAssertEqual(client.tombstones.first?.2, deletedAt)
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testFirstRunRetargetsSignedOutEditsToPulledRemoteDefaults() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let localSettingsID = UUID(uuidString: "00000000-0000-0000-0000-000000003211")!
        let remoteSettingsID = UUID(uuidString: "00000000-0000-0000-0000-000000003212")!
        let localBenchID = UUID(uuidString: "00000000-0000-0000-0000-000000003213")!
        let remoteBenchID = UUID(uuidString: "00000000-0000-0000-0000-000000003214")!

        let settings = UserSettings(
            id: localSettingsID,
            weightUnit: .pounds,
            defaultRestTimerSeconds: 180,
            updatedAt: Date(timeIntervalSince1970: 200)
        )
        let bench = Exercise(
            id: localBenchID,
            seedIdentifier: "bench-press",
            name: "Local Renamed Bench",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            isSeeded: true,
            updatedAt: Date(timeIntervalSince1970: 210)
        )
        context.insert(settings)
        context.insert(bench)
        let recorder = SyncOutboxRecorder()
        try recorder.recordUpdate(
            entityKind: .userSettings,
            entityID: settings.id,
            ownerTokenIdentifier: nil,
            context: context,
            now: Date(timeIntervalSince1970: 200)
        )
        try recorder.recordUpdate(
            entityKind: .exercise,
            entityID: bench.id,
            ownerTokenIdentifier: nil,
            context: context,
            now: Date(timeIntervalSince1970: 210)
        )
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [
                    UserSettingsSyncRecord(
                        clientId: remoteSettingsID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 30,
                        weightUnitRaw: "kilograms",
                        defaultRestTimerSeconds: 120,
                        hasCompletedOnboarding: true
                    )
                ],
                exercises: [
                    ExerciseSyncRecord(
                        clientId: remoteBenchID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 31,
                        seedIdentifier: "bench-press",
                        name: "Remote Bench",
                        categoryRaw: "strength",
                        equipmentRaw: "barbell",
                        primaryMuscleRaw: "Chest",
                        primaryMuscleGroupRaw: "chest",
                        notes: "",
                        isArchived: false,
                        isSeeded: true
                    )
                ],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 30, exercises: 31),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        let syncedSettings = try context.fetch(FetchDescriptor<UserSettings>())
        let syncedExercises = try context.fetch(FetchDescriptor<Exercise>())
        XCTAssertEqual(syncedSettings.map(\.id), [remoteSettingsID])
        XCTAssertEqual(syncedSettings.first?.weightUnitRaw, "pounds")
        XCTAssertEqual(syncedSettings.first?.defaultRestTimerSeconds, 180)
        XCTAssertEqual(syncedExercises.map(\.id), [remoteBenchID])
        XCTAssertEqual(syncedExercises.first?.name, "Local Renamed Bench")
        XCTAssertEqual(client.upsertedSettings.map(\.clientId), [remoteSettingsID.uuidString.lowercased()])
        XCTAssertEqual(client.upsertedSettings.first?.defaultRestTimerSeconds, 180)
        XCTAssertEqual(client.upsertedExercises.map(\.clientId), [remoteBenchID.uuidString.lowercased()])
        XCTAssertEqual(client.upsertedExercises.first?.name, "Local Renamed Bench")
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testIgnoredStaleSettingsPushRefetchesRemoteAfterAdoption() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let localSettingsID = UUID(uuidString: "00000000-0000-0000-0000-000000003215")!
        let remoteSettingsID = UUID(uuidString: "00000000-0000-0000-0000-000000003216")!

        let settings = UserSettings(
            id: localSettingsID,
            weightUnit: .pounds,
            defaultRestTimerSeconds: 90,
            updatedAt: Date(timeIntervalSince1970: 10)
        )
        context.insert(settings)
        try SyncOutboxRecorder().recordUpdate(
            entityKind: .userSettings,
            entityID: settings.id,
            ownerTokenIdentifier: nil,
            context: context,
            now: Date(timeIntervalSince1970: 10)
        )
        try context.save()

        let remoteRecord = UserSettingsSyncRecord(
            clientId: remoteSettingsID.uuidString.lowercased(),
            createdAt: 5,
            updatedAt: 20,
            deletedAt: nil,
            serverUpdatedAt: 30,
            weightUnitRaw: "kilograms",
            defaultRestTimerSeconds: 120,
            hasCompletedOnboarding: true
        )
        let client = FakeSyncClient()
        client.userSettingsMutationResults = [
            SyncMutationResult(status: "ignored_stale", serverUpdatedAt: 30)
        ]
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [remoteRecord],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 30, exercises: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
            SyncFetchChangesResponse(
                userSettings: [remoteRecord],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 30, exercises: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        let syncedSettings = try XCTUnwrap(context.fetch(FetchDescriptor<UserSettings>()).first)
        XCTAssertEqual(syncedSettings.id, remoteSettingsID)
        XCTAssertEqual(syncedSettings.weightUnitRaw, "kilograms")
        XCTAssertEqual(syncedSettings.defaultRestTimerSeconds, 120)
        XCTAssertEqual(syncedSettings.updatedAt, Date(timeIntervalSince1970: 20))
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
        XCTAssertEqual(client.upsertedSettings.map(\.clientId), [remoteSettingsID.uuidString.lowercased()])
        XCTAssertEqual(client.fetchRequests.count, 2)
        XCTAssertEqual(client.fetchRequests.first?.cursors.userSettings, 0)
        XCTAssertLessThan(try XCTUnwrap(client.fetchRequests.last?.cursors.userSettings), 30)
    }

    func testIgnoredStaleWorkoutSessionPushRewindsWorkoutSessionCursor() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000005501")!
        let state = SyncCursorState(
            ownerTokenIdentifier: owner,
            workoutSessionsCursor: 50,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        )
        let session = WorkoutSession(
            id: sessionID,
            title: "Local Push",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 20),
            syncOwnerTokenIdentifier: owner
        )
        context.insert(state)
        context.insert(session)
        try SyncOutboxRecorder().recordUpdate(
            entityKind: .workoutSession,
            entityID: session.id,
            ownerTokenIdentifier: owner,
            context: context,
            now: Date(timeIntervalSince1970: 20)
        )
        try context.save()

        let client = FakeSyncClient()
        client.workoutSessionMutationResults = [
            SyncMutationResult(status: "ignored_stale", serverUpdatedAt: 40)
        ]
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 50),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            ),
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [
                    WorkoutSessionSyncRecord(
                        clientId: sessionID.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 30,
                        deletedAt: nil,
                        serverUpdatedAt: 40,
                        title: "Remote Push",
                        startedAt: 100,
                        endedAt: 200,
                        durationSeconds: 100,
                        notes: "",
                        referenceNotes: nil,
                        statusRaw: "completed",
                        sourceRaw: "blank",
                        sourceSessionID: nil,
                        healthLinkID: nil
                    )
                ],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, workoutSessions: 40),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(client.fetchRequests.map(\.cursors.workoutSessions), [50, 39])
        XCTAssertEqual(session.title, "Remote Push")
        XCTAssertEqual(state.workoutSessionsCursor, 40)
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testFirstRunDoesNotBootstrapRowsOwnedByDifferentOwner() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000003104")!,
            name: "Other Owner Squat",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Quads",
            syncOwnerTokenIdentifier: "issuer|owner_b"
        )
        context.insert(exercise)
        try context.save()

        let client = FakeSyncClient()
        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertTrue(client.upsertedExercises.isEmpty)
        XCTAssertEqual(exercise.syncOwnerTokenIdentifier, "issuer|owner_b")
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testRunClassifiesOfflinePushAsTransientAtTheCoordinatorSeam() async throws {
        let owner = "issuer|owner_a"
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Private workout content",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Quads",
            syncOwnerTokenIdentifier: owner
        )
        context.insert(exercise)
        try SyncOutboxRecorder().recordUpdate(
            entityKind: .exercise,
            entityID: exercise.id,
            ownerTokenIdentifier: owner,
            context: context,
            now: Date(timeIntervalSince1970: 100)
        )
        try context.save()

        let client = FakeSyncClient()
        client.error = URLError(.notConnectedToInternet)
        let sink = RecordingSyncObservationSink()
        let observability = SyncObservability(sink: sink)
        let result = try await SyncCoordinator(
            client: client,
            observability: observability
        ).run(ownerTokenIdentifier: owner, context: context)

        let entry = try XCTUnwrap(context.fetch(FetchDescriptor<SyncOutboxEntry>()).first)
        XCTAssertEqual(result.transientCondition, .networkUnavailable)
        XCTAssertEqual(entry.status, .pending)
        XCTAssertNil(entry.lastErrorMessage)
        XCTAssertTrue(sink.observations.contains {
            $0.kind == .breadcrumb
                && $0.phase == .pull
                && $0.outcome == .completed
        })
        XCTAssertFalse(sink.observations.contains { $0.kind == .durableFailure })
        XCTAssertFalse(String(describing: sink.observations).contains(owner))
        XCTAssertFalse(String(describing: sink.observations).contains("Private workout content"))
    }

    func testTransientRetryRestoresPreviouslyDurableOutboxFailure() async throws {
        let owner = "issuer|owner_a"
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        context.insert(SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        ))
        let exercise = Exercise(
            name: "Deadlift",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Hamstrings",
            syncOwnerTokenIdentifier: owner
        )
        let entry = SyncOutboxEntry(
            entityKind: .exercise,
            entityID: exercise.id,
            operation: .update,
            status: .failed,
            ownerTokenIdentifier: owner,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 200),
            lastAttemptAt: Date(timeIntervalSince1970: 150),
            attemptCount: 1,
            lastErrorMessage: "durable push failure"
        )
        context.insert(exercise)
        context.insert(entry)
        try context.save()

        let client = FakeSyncClient()
        client.error = URLError(.notConnectedToInternet)

        let result = try await SyncCoordinator(client: client).run(
            ownerTokenIdentifier: owner,
            context: context
        )

        XCTAssertEqual(result.transientCondition, .networkUnavailable)
        XCTAssertEqual(entry.status, .failed)
        XCTAssertEqual(entry.lastErrorMessage, "durable push failure")
        XCTAssertEqual(entry.attemptCount, 2)
    }

    func testFirstRunTransientRetryPreservesPreviouslyDurableOutboxFailure() async throws {
        let owner = "issuer|owner_a"
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Deadlift",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Hamstrings",
            syncOwnerTokenIdentifier: owner
        )
        let entry = SyncOutboxEntry(
            entityKind: .exercise,
            entityID: exercise.id,
            operation: .update,
            status: .failed,
            ownerTokenIdentifier: owner,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 200),
            lastAttemptAt: Date(timeIntervalSince1970: 150),
            attemptCount: 1,
            lastErrorMessage: "durable push failure"
        )
        context.insert(exercise)
        context.insert(entry)
        try context.save()

        let client = FakeSyncClient()
        client.error = URLError(.notConnectedToInternet)

        let result = try await SyncCoordinator(client: client).run(
            ownerTokenIdentifier: owner,
            context: context
        )

        XCTAssertEqual(result.transientCondition, .networkUnavailable)
        XCTAssertEqual(entry.status, .failed)
        XCTAssertEqual(entry.lastErrorMessage, "durable push failure")
        XCTAssertEqual(entry.attemptCount, 2)
    }

    func testTransientExitDoesNotClearAnUnattemptedDurableOutboxFailure() async throws {
        let owner = "issuer|owner_a"
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        context.insert(SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        ))
        let settings = UserSettings(syncOwnerTokenIdentifier: owner)
        let exercise = Exercise(
            name: "Deadlift",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Hamstrings",
            syncOwnerTokenIdentifier: owner
        )
        let failedEntry = SyncOutboxEntry(
            entityKind: .exercise,
            entityID: exercise.id,
            operation: .update,
            status: .failed,
            ownerTokenIdentifier: owner,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 200),
            lastAttemptAt: Date(timeIntervalSince1970: 150),
            attemptCount: 1,
            lastErrorMessage: "durable push failure"
        )
        context.insert(settings)
        context.insert(exercise)
        context.insert(failedEntry)
        try SyncOutboxRecorder().recordUpdate(
            entityKind: .userSettings,
            entityID: settings.id,
            ownerTokenIdentifier: owner,
            context: context,
            now: Date(timeIntervalSince1970: 300)
        )
        try context.save()

        let client = FakeSyncClient()
        client.error = URLError(.notConnectedToInternet)

        let result = try await SyncCoordinator(client: client).run(
            ownerTokenIdentifier: owner,
            context: context
        )

        XCTAssertEqual(result.transientCondition, .networkUnavailable)
        let entries = try context.fetch(FetchDescriptor<SyncOutboxEntry>())
        let settingsEntry = try XCTUnwrap(entries.first { $0.entityKind == .userSettings })
        XCTAssertEqual(settingsEntry.status, .pending)
        XCTAssertEqual(settingsEntry.attemptCount, 1)
        XCTAssertEqual(failedEntry.status, .failed)
        XCTAssertEqual(failedEntry.lastErrorMessage, "durable push failure")
        XCTAssertEqual(failedEntry.attemptCount, 1)
    }

    func testPendingEntryPushesBeforeDurableRetryAtTheSameDependencyRank() async throws {
        struct PushError: LocalizedError {
            var errorDescription: String? { "durable push failure" }
        }

        let owner = "issuer|owner_a"
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        context.insert(SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        ))
        let failedExercise = Exercise(
            name: "Failed Exercise",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Back",
            syncOwnerTokenIdentifier: owner
        )
        let pendingExercise = Exercise(
            name: "Pending Exercise",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            syncOwnerTokenIdentifier: owner
        )
        let failedEntry = SyncOutboxEntry(
            entityKind: .exercise,
            entityID: failedExercise.id,
            operation: .update,
            status: .failed,
            ownerTokenIdentifier: owner,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 100),
            lastAttemptAt: Date(timeIntervalSince1970: 100),
            attemptCount: 1,
            lastErrorMessage: "previous durable failure"
        )
        let pendingEntry = SyncOutboxEntry(
            entityKind: .exercise,
            entityID: pendingExercise.id,
            operation: .update,
            ownerTokenIdentifier: owner,
            now: Date(timeIntervalSince1970: 200)
        )
        context.insert(failedExercise)
        context.insert(pendingExercise)
        context.insert(failedEntry)
        context.insert(pendingEntry)
        try context.save()

        let client = FakeSyncClient()
        client.onUpsertExercise = { payload in
            if payload.clientId == failedExercise.id.uuidString.lowercased() {
                throw PushError()
            }
        }

        _ = try await SyncCoordinator(client: client).run(
            ownerTokenIdentifier: owner,
            context: context
        )

        XCTAssertEqual(client.upsertedExercises.map(\.clientId), [
            pendingExercise.id.uuidString.lowercased(),
        ])
        let entries = try context.fetch(FetchDescriptor<SyncOutboxEntry>())
        XCTAssertFalse(entries.contains { $0.id == pendingEntry.id })
        XCTAssertEqual(failedEntry.status, .failed)
        XCTAssertEqual(failedEntry.lastErrorMessage, "durable push failure")
        XCTAssertEqual(failedEntry.attemptCount, 2)
    }

    func testCancellationRestoresPreviouslyDurableOutboxFailure() async throws {
        let owner = "issuer|owner_a"
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        context.insert(SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        ))
        let exercise = Exercise(
            name: "Deadlift",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Hamstrings",
            syncOwnerTokenIdentifier: owner
        )
        let entry = SyncOutboxEntry(
            entityKind: .exercise,
            entityID: exercise.id,
            operation: .update,
            status: .failed,
            ownerTokenIdentifier: owner,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 200),
            lastAttemptAt: Date(timeIntervalSince1970: 150),
            attemptCount: 1,
            lastErrorMessage: "durable push failure"
        )
        context.insert(exercise)
        context.insert(entry)
        try context.save()

        let client = FakeSyncClient()
        client.onUpsertExercise = { _ in
            throw CancellationError()
        }

        do {
            _ = try await SyncCoordinator(client: client).run(
                ownerTokenIdentifier: owner,
                context: context
            )
            XCTFail("Expected cancellation")
        } catch is CancellationError {
        }

        XCTAssertEqual(entry.status, .failed)
        XCTAssertEqual(entry.lastErrorMessage, "durable push failure")
        XCTAssertEqual(entry.attemptCount, 2)
    }

    func testPullsPropagateCancellation() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let client = FakeSyncClient()
        client.fetchError = CancellationError()

        do {
            _ = try await SyncCoordinator(client: client).run(
                ownerTokenIdentifier: "issuer|owner_a",
                context: container.mainContext
            )
            XCTFail("Expected cancellation")
        } catch is CancellationError {
        }

        let owner = "issuer|owner_a"
        let postPushContainer = try SwiftDataTestSupport.makeInMemoryContainer()
        let postPushContext = postPushContainer.mainContext
        postPushContext.insert(SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        ))
        let exercise = Exercise(
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            syncOwnerTokenIdentifier: owner
        )
        postPushContext.insert(exercise)
        try SyncOutboxRecorder().recordUpdate(
            entityKind: .exercise,
            entityID: exercise.id,
            ownerTokenIdentifier: owner,
            context: postPushContext,
            now: Date(timeIntervalSince1970: 100)
        )
        try postPushContext.save()
        let postPushClient = FakeSyncClient()
        postPushClient.onUpsertExercise = { _ in
            postPushClient.fetchError = CancellationError()
        }

        do {
            _ = try await SyncCoordinator(client: postPushClient).run(
                ownerTokenIdentifier: owner,
                context: postPushContext
            )
            XCTFail("Expected cancellation")
        } catch is CancellationError {
        }
    }

    func testRunRetriesPreviouslyFailedEntryOnNextRun() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000003004")!,
            name: "Deadlift",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Hamstrings"
        )
        exercise.syncOwnerTokenIdentifier = "issuer|owner_a"
        context.insert(exercise)
        let entry = SyncOutboxEntry(
            entityKind: .exercise,
            entityID: exercise.id,
            operation: .update,
            status: .failed,
            ownerTokenIdentifier: "issuer|owner_a",
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 200)
        )
        entry.lastErrorMessage = "offline"
        context.insert(entry)
        try context.save()

        let client = FakeSyncClient()
        let coordinator = SyncCoordinator(client: client)
        try await coordinator.run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertEqual(client.upsertedExercises.map { $0.clientId }, [exercise.id.uuidString.lowercased()])
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testRunRetriesFailedWorkoutSessionPushOnNextRunWithoutDuplicatingEntries() async throws {
        struct PushError: LocalizedError { var errorDescription: String? { "offline" } }
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let session = WorkoutSession(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000005601")!,
            title: "Retry Push",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank
        )
        context.insert(session)
        try SyncOutboxRecorder().recordCreate(
            entityKind: .workoutSession,
            entityID: session.id,
            ownerTokenIdentifier: owner,
            context: context,
            now: Date(timeIntervalSince1970: 100)
        )
        try context.save()

        let firstClient = FakeSyncClient()
        firstClient.error = PushError()
        try await SyncCoordinator(client: firstClient).run(ownerTokenIdentifier: owner, context: context)

        var entries = try context.fetch(FetchDescriptor<SyncOutboxEntry>())
        let failedEntry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(failedEntry.status, .failed)
        XCTAssertEqual(failedEntry.attemptCount, 1)
        XCTAssertEqual(failedEntry.lastErrorMessage, "offline")

        let retryClient = FakeSyncClient()
        try await SyncCoordinator(client: retryClient, clock: { Date.now.addingTimeInterval(60) }).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(retryClient.upsertedWorkoutSessions.map(\.clientId), [session.id.uuidString.lowercased()])
        XCTAssertEqual(retryClient.operationLog, ["upsertWorkoutSession:\(session.id.uuidString.lowercased())"])
        entries = try context.fetch(FetchDescriptor<SyncOutboxEntry>())
        XCTAssertTrue(entries.isEmpty)
    }

    func testRunDoesNotPushModelOwnedByDifferentOwner() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000003005")!,
            name: "Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Shoulders"
        )
        exercise.syncOwnerTokenIdentifier = "issuer|owner_b"
        context.insert(exercise)
        try SyncOutboxRecorder().recordUpdate(entityKind: .exercise, entityID: exercise.id, ownerTokenIdentifier: "issuer|owner_a", context: context, now: Date(timeIntervalSince1970: 100))
        try context.save()

        let client = FakeSyncClient()
        let coordinator = SyncCoordinator(client: client)
        try await coordinator.run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertEqual(client.upsertedExercises.count, 0)
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testRunContinuesAfterOwnerMismatchWhenLaterEntriesAreValid() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let owner = "issuer|owner_a"
        let otherOwner = "issuer|owner_b"
        let state = try SyncCursorState.state(for: owner, context: context)
        state.hasBootstrappedSettingsExercises = true
        state.hasBootstrappedWorkoutGraph = true

        let otherSession = WorkoutSession(
            title: "Other Owner",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200),
            durationSeconds: 100,
            status: .completed,
            source: .blank,
            syncOwnerTokenIdentifier: otherOwner
        )
        let otherLoggedExercise = LoggedExercise(orderIndex: 0, exerciseSnapshotName: "Bench Press")
        let otherSet = LoggedSet(orderIndex: 0, weight: 100, reps: 5, isCompleted: true)
        otherLoggedExercise.session = otherSession
        otherSet.loggedExercise = otherLoggedExercise
        otherSession.loggedExercises.append(otherLoggedExercise)
        otherLoggedExercise.sets.append(otherSet)

        let ownedSession = WorkoutSession(
            title: "Owned Session",
            startedAt: Date(timeIntervalSince1970: 300),
            endedAt: Date(timeIntervalSince1970: 400),
            durationSeconds: 100,
            status: .completed,
            source: .blank,
            syncOwnerTokenIdentifier: owner
        )
        let ownedLoggedExercise = LoggedExercise(orderIndex: 0, exerciseSnapshotName: "Squat")
        let ownedSet = LoggedSet(orderIndex: 0, weight: 200, reps: 5, isCompleted: true)
        ownedLoggedExercise.session = ownedSession
        ownedSet.loggedExercise = ownedLoggedExercise
        ownedSession.loggedExercises.append(ownedLoggedExercise)
        ownedLoggedExercise.sets.append(ownedSet)

        context.insert(otherSession)
        context.insert(otherLoggedExercise)
        context.insert(otherSet)
        context.insert(ownedSession)
        context.insert(ownedLoggedExercise)
        context.insert(ownedSet)
        let staleEntry = SyncOutboxEntry(
            entityKind: .loggedSet,
            entityID: otherSet.id,
            operation: .update,
            status: .failed,
            ownerTokenIdentifier: owner,
            createdAt: Date(timeIntervalSince1970: 500),
            updatedAt: Date(timeIntervalSince1970: 600)
        )
        context.insert(staleEntry)
        try context.save()

        let client = FakeSyncClient()
        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(client.upsertedLoggedSets.map(\.clientId), [ownedSet.id.uuidString.lowercased()])
        let entries = try context.fetch(FetchDescriptor<SyncOutboxEntry>())
        XCTAssertFalse(entries.contains { $0.entityID == otherSet.id })
        XCTAssertFalse(entries.contains { $0.entityID == ownedSet.id })
    }

    func testRunTombstonesMissingExerciseForUpdateEntry() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000003006")!
        try SyncOutboxRecorder().recordUpdate(entityKind: .exercise, entityID: exerciseID, ownerTokenIdentifier: "issuer|owner_a", context: context, now: Date(timeIntervalSince1970: 100))
        try context.save()

        let client = FakeSyncClient()
        let coordinator = SyncCoordinator(client: client)
        try await coordinator.run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertEqual(client.tombstones.count, 1)
        XCTAssertEqual(client.tombstones.first?.0, .exercise)
        XCTAssertEqual(client.tombstones.first?.1, exerciseID)
        XCTAssertEqual(client.tombstones.first?.2, Date(timeIntervalSince1970: 100))
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testRunRetriesMissingExerciseTombstoneWithOriginalTimestamp() async throws {
        struct PushError: LocalizedError { var errorDescription: String? { "offline" } }
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000003010")!
        try SyncOutboxRecorder().recordUpdate(entityKind: .exercise, entityID: exerciseID, ownerTokenIdentifier: "issuer|owner_a", context: context, now: Date(timeIntervalSince1970: 100))
        try context.save()

        let firstClient = FakeSyncClient()
        firstClient.error = PushError()
        let coordinator = SyncCoordinator(client: firstClient)
        try await coordinator.run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        let failedEntry = try XCTUnwrap(context.fetch(FetchDescriptor<SyncOutboxEntry>()).first)
        XCTAssertEqual(failedEntry.status, .failed)
        XCTAssertEqual(failedEntry.createdAt, Date(timeIntervalSince1970: 100))
        XCTAssertNotEqual(failedEntry.updatedAt, Date(timeIntervalSince1970: 100))

        let retryClient = FakeSyncClient()
        try await SyncCoordinator(client: retryClient, clock: { Date.now.addingTimeInterval(60) }).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertEqual(retryClient.tombstones.count, 1)
        XCTAssertEqual(retryClient.tombstones.first?.0, .exercise)
        XCTAssertEqual(retryClient.tombstones.first?.1, exerciseID)
        XCTAssertEqual(retryClient.tombstones.first?.2, Date(timeIntervalSince1970: 100))
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testRunUsesDeleteIntentTimestampForAttemptedMissingExerciseTombstone() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000003011")!
        let recorder = SyncOutboxRecorder()
        try recorder.recordUpdate(entityKind: .exercise, entityID: exerciseID, ownerTokenIdentifier: "issuer|owner_a", context: context, now: Date(timeIntervalSince1970: 100))
        let entry = try XCTUnwrap(context.fetch(FetchDescriptor<SyncOutboxEntry>()).first)
        recorder.markInFlight(entry, now: Date(timeIntervalSince1970: 150))
        try recorder.recordDelete(entityKind: .exercise, entityID: exerciseID, ownerTokenIdentifier: "issuer|owner_a", context: context, now: Date(timeIntervalSince1970: 200))
        try context.save()

        let client = FakeSyncClient()
        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertEqual(client.tombstones.count, 1)
        XCTAssertEqual(client.tombstones.first?.0, .exercise)
        XCTAssertEqual(client.tombstones.first?.1, exerciseID)
        XCTAssertEqual(client.tombstones.first?.2, Date(timeIntervalSince1970: 200))
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testRunRetriesMissingDeleteTombstoneWithDeleteIntentTimestamp() async throws {
        struct PushError: LocalizedError { var errorDescription: String? { "offline" } }
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exerciseID = UUID(uuidString: "00000000-0000-0000-0000-000000003012")!
        let recorder = SyncOutboxRecorder()
        try recorder.recordUpdate(entityKind: .exercise, entityID: exerciseID, ownerTokenIdentifier: "issuer|owner_a", context: context, now: Date(timeIntervalSince1970: 100))
        let entry = try XCTUnwrap(context.fetch(FetchDescriptor<SyncOutboxEntry>()).first)
        recorder.markInFlight(entry, now: Date(timeIntervalSince1970: 150))
        try recorder.recordDelete(entityKind: .exercise, entityID: exerciseID, ownerTokenIdentifier: "issuer|owner_a", context: context, now: Date(timeIntervalSince1970: 200))
        try context.save()

        let firstClient = FakeSyncClient()
        firstClient.error = PushError()
        try await SyncCoordinator(client: firstClient).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        let failedEntry = try XCTUnwrap(context.fetch(FetchDescriptor<SyncOutboxEntry>()).first)
        XCTAssertEqual(failedEntry.status, .failed)
        XCTAssertEqual(failedEntry.createdAt, Date(timeIntervalSince1970: 200))
        XCTAssertNotEqual(failedEntry.updatedAt, Date(timeIntervalSince1970: 200))

        let retryClient = FakeSyncClient()
        try await SyncCoordinator(client: retryClient, clock: { Date.now.addingTimeInterval(60) }).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertEqual(retryClient.tombstones.count, 1)
        XCTAssertEqual(retryClient.tombstones.first?.0, .exercise)
        XCTAssertEqual(retryClient.tombstones.first?.1, exerciseID)
        XCTAssertEqual(retryClient.tombstones.first?.2, Date(timeIntervalSince1970: 200))
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testRunPullsRemoteExerciseAndAdvancesCursor() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [
                    ExerciseSyncRecord(
                        clientId: "00000000-0000-0000-0000-000000004001",
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 30,
                        seedIdentifier: nil,
                        name: "Remote Bench",
                        categoryRaw: "strength",
                        equipmentRaw: "barbell",
                        primaryMuscleRaw: "Chest",
                        primaryMuscleGroupRaw: "chest",
                        notes: "",
                        isArchived: false,
                        isSeeded: false
                    )
                ],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 30),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        let exercises = try context.fetch(FetchDescriptor<Exercise>())
        let cursor = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)
        XCTAssertEqual(exercises.count, 1)
        XCTAssertEqual(exercises.first?.name, "Remote Bench")
        XCTAssertEqual(exercises.first?.syncOwnerTokenIdentifier, "issuer|owner_a")
        XCTAssertEqual(cursor.exercisesCursor, 30)
    }

    func testRunKeepsLocalNewerExerciseWhenRemoteIsOlder() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000004002")!,
            name: "Local Name",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            syncOwnerTokenIdentifier: "issuer|owner_a",
            updatedAt: Date(timeIntervalSince1970: 50)
        )
        context.insert(exercise)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [
                    ExerciseSyncRecord(
                        clientId: exercise.id.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 30,
                        seedIdentifier: nil,
                        name: "Remote Older Name",
                        categoryRaw: "strength",
                        equipmentRaw: "barbell",
                        primaryMuscleRaw: "Chest",
                        primaryMuscleGroupRaw: "chest",
                        notes: "",
                        isArchived: false,
                        isSeeded: false
                    )
                ],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 30),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertEqual(exercise.name, "Local Name")
    }

    func testRunKeepsLocalExerciseTombstoneWhenRemoteIsActive() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000004005")!,
            name: "Deleted Local",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            syncOwnerTokenIdentifier: "issuer|owner_a",
            updatedAt: Date(timeIntervalSince1970: 20),
            deletedAt: Date(timeIntervalSince1970: 20)
        )
        context.insert(exercise)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [
                    ExerciseSyncRecord(
                        clientId: exercise.id.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 40,
                        deletedAt: nil,
                        serverUpdatedAt: 45,
                        seedIdentifier: nil,
                        name: "Restored Remote",
                        categoryRaw: "future-strength",
                        equipmentRaw: "future-bar",
                        primaryMuscleRaw: "Future Chest",
                        primaryMuscleGroupRaw: "future-chest",
                        notes: "Restored",
                        isArchived: false,
                        isSeeded: false
                    )
                ],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 45),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertEqual(exercise.name, "Deleted Local")
        XCTAssertEqual(exercise.categoryRaw, "strength")
        XCTAssertEqual(exercise.equipmentRaw, "barbell")
        XCTAssertEqual(exercise.primaryMuscleRaw, "Chest")
        XCTAssertNotNil(exercise.deletedAt)
    }

    func testRunKeepsLocalSettingsTombstoneWhenRemoteIsActive() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let settings = UserSettings(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000004006")!,
            weightUnit: .pounds,
            defaultRestTimerSeconds: 90,
            hasCompletedOnboarding: false,
            syncOwnerTokenIdentifier: "issuer|owner_a",
            updatedAt: Date(timeIntervalSince1970: 20),
            deletedAt: Date(timeIntervalSince1970: 20)
        )
        context.insert(settings)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [
                    UserSettingsSyncRecord(
                        clientId: settings.id.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 40,
                        deletedAt: nil,
                        serverUpdatedAt: 45,
                        weightUnitRaw: "kilograms",
                        defaultRestTimerSeconds: 120,
                        hasCompletedOnboarding: true
                    )
                ],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 45, exercises: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertEqual(settings.weightUnitRaw, "pounds")
        XCTAssertEqual(settings.defaultRestTimerSeconds, 90)
        XCTAssertFalse(settings.hasCompletedOnboarding)
        XCTAssertNotNil(settings.deletedAt)
    }

    func testRunAppliesRemoteSettingsWithoutOutboxCascade() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let settings = UserSettings(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000004003")!,
            weightUnit: .pounds,
            syncOwnerTokenIdentifier: "issuer|owner_a",
            updatedAt: Date(timeIntervalSince1970: 10)
        )
        context.insert(settings)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [
                    UserSettingsSyncRecord(
                        clientId: settings.id.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 25,
                        weightUnitRaw: "kilograms",
                        defaultRestTimerSeconds: 150,
                        hasCompletedOnboarding: true
                    )
                ],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 25, exercises: 0),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertEqual(settings.weightUnit, .kilograms)
        XCTAssertEqual(settings.defaultRestTimerSeconds, 150)
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testRunPullsUntilNoMoreAndUsesAdvancedCursors() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 10, exercises: 20),
                hasMore: SyncHasMore(userSettings: false, exercises: true)
            ),
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 10, exercises: 40),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        let cursor = try XCTUnwrap(context.fetch(FetchDescriptor<SyncCursorState>()).first)
        XCTAssertEqual(client.fetchRequests.map(\.cursors.exercises), [0, 20])
        XCTAssertEqual(cursor.userSettingsCursor, 10)
        XCTAssertEqual(cursor.exercisesCursor, 40)
    }

    func testRunDoesNotApplyRemoteExerciseToDifferentOwnerLocalRow() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000004004")!,
            name: "Other Owner Name",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            syncOwnerTokenIdentifier: "issuer|owner_b",
            updatedAt: Date(timeIntervalSince1970: 10)
        )
        context.insert(exercise)
        try context.save()

        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [
                    ExerciseSyncRecord(
                        clientId: exercise.id.uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 30,
                        seedIdentifier: nil,
                        name: "Remote Owner A Name",
                        categoryRaw: "strength",
                        equipmentRaw: "barbell",
                        primaryMuscleRaw: "Chest",
                        primaryMuscleGroupRaw: "chest",
                        notes: "",
                        isArchived: false,
                        isSeeded: false
                    )
                ],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [],
                cursors: SyncChangeCursors(userSettings: 0, exercises: 30),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]

        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertEqual(exercise.name, "Other Owner Name")
        XCTAssertEqual(exercise.syncOwnerTokenIdentifier, "issuer|owner_b")
        XCTAssertEqual(try context.fetch(FetchDescriptor<Exercise>()).count, 1)
    }

    func testRunDoesNotTombstoneModelOwnedByDifferentOwner() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000003009")!,
            name: "Other Owner Squat",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Quads"
        )
        exercise.syncOwnerTokenIdentifier = "issuer|owner_b"
        exercise.markDeleted(now: Date(timeIntervalSince1970: 120))
        context.insert(exercise)
        try SyncOutboxRecorder().recordDelete(entityKind: .exercise, entityID: exercise.id, ownerTokenIdentifier: "issuer|owner_a", context: context, now: Date(timeIntervalSince1970: 130))
        try context.save()

        let client = FakeSyncClient()
        let coordinator = SyncCoordinator(client: client)
        try await coordinator.run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        XCTAssertTrue(client.tombstones.isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }

    func testRunKeepsPushingPastARejectedEntry() async throws {
        struct PushError: LocalizedError { var errorDescription: String? { "offline" } }
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let failedExercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000003007")!,
            name: "Curl",
            category: .strength,
            equipment: .dumbbell,
            primaryMuscle: "Biceps"
        )
        let pendingExercise = Exercise(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000003008")!,
            name: "Row",
            category: .strength,
            equipment: .dumbbell,
            primaryMuscle: "Back"
        )
        context.insert(failedExercise)
        context.insert(pendingExercise)
        let recorder = SyncOutboxRecorder()
        try recorder.recordUpdate(entityKind: .exercise, entityID: failedExercise.id, ownerTokenIdentifier: "issuer|owner_a", context: context, now: Date(timeIntervalSince1970: 100))
        try recorder.recordUpdate(entityKind: .exercise, entityID: pendingExercise.id, ownerTokenIdentifier: "issuer|owner_a", context: context, now: Date(timeIntervalSince1970: 200))
        try context.save()

        let client = FakeSyncClient()
        let failedID = failedExercise.id.uuidString.lowercased()
        client.onUpsertExercise = { record in
            if record.clientId == failedID { throw SyncServerRejection(code: nil, message: "offline") }
        }
        let coordinator = SyncCoordinator(client: client)
        try await coordinator.run(ownerTokenIdentifier: "issuer|owner_a", context: context)

        let entries = try context.fetch(FetchDescriptor<SyncOutboxEntry>())
        let failedEntry = try XCTUnwrap(entries.first { $0.entityID == failedExercise.id })
        XCTAssertEqual(failedEntry.status, .failed)
        XCTAssertEqual(failedEntry.lastErrorMessage, "offline")
        XCTAssertEqual(failedEntry.rejectionCount, 1)
        // #96: one rejected record no longer holds back the rest of the queue.
        XCTAssertFalse(entries.contains { $0.entityID == pendingExercise.id })
        XCTAssertEqual(client.upsertedExercises.map(\.clientId), [pendingExercise.id.uuidString.lowercased()])
    }

    /// Entries without a local record upload as tombstones, so one log shows
    /// the order across every kind. Each entry sorts before the next by one
    /// key while the keys after it say the opposite.
    func testRunUploadsInDependencyRetryTimeAndIDOrder() async throws {
        let owner = "issuer|owner_a"
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        context.insert(SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        ))
        func entry(
            _ kind: SyncEntityKind, _ operation: SyncOperation, _ status: SyncOutboxStatus = .pending,
            updated: TimeInterval, created: TimeInterval = 50, id: String
        ) -> SyncOutboxEntry {
            SyncOutboxEntry(
                entityKind: kind,
                entityID: UUID(uuidString: "00000000-0000-0000-0000-0000000000\(id)")!,
                operation: operation,
                status: status,
                ownerTokenIdentifier: owner,
                createdAt: Date(timeIntervalSince1970: created),
                updatedAt: Date(timeIntervalSince1970: updated)
            )
        }
        let expected = [
            entry(.userSettings, .update, .failed, updated: 900, id: "FF"),
            entry(.exercise, .update, updated: 500, created: 400, id: "F5"),
            entry(.exercise, .delete, updated: 600, created: 200, id: "F4"),
            entry(.exercise, .create, updated: 600, created: 300, id: "9A"),
            entry(.exercise, .update, updated: 600, created: 300, id: "A9"),
            entry(.exercise, .update, .failed, updated: 100, id: "01"),
            // A deleted set ranks with a live workout, and the reverse below.
            entry(.workoutSession, .create, updated: 90, id: "E2"),
            entry(.loggedSet, .delete, updated: 95, id: "E1"),
            entry(.loggedExercise, .delete, updated: 80, id: "D2"),
            entry(.loggedExercise, .update, updated: 85, id: "D1"),
            entry(.loggedSet, .create, updated: 70, id: "C2"),
            entry(.workoutSession, .delete, updated: 75, id: "C1"),
            entry(.workoutTemplate, .update, updated: 60, id: "B2"),
            entry(.workoutTemplate, .delete, updated: 65, id: "B1"),
        ]
        let expectedIDs = expected.map(\.entityID)
        for entry in expected.reversed() {
            context.insert(entry)
            try context.save()
        }

        let client = FakeSyncClient()
        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(client.tombstones.map(\.1), expectedIDs)
    }

    func testRunSendsOnlyTheOwnersDueEntries() async throws {
        let owner = "issuer|owner_a"
        let now = Date(timeIntervalSince1970: 1_000)
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        context.insert(SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        ))
        func insertEntry(
            _ kind: SyncEntityKind = .exercise, _ status: SyncOutboxStatus = .pending,
            owner entryOwner: String?, nextAttemptAt: Date? = nil
        ) -> UUID {
            let entry = SyncOutboxEntry(
                entityKind: kind, entityID: UUID(), operation: .delete, status: status,
                ownerTokenIdentifier: entryOwner, createdAt: now, updatedAt: now
            )
            entry.nextAttemptAt = nextAttemptAt
            context.insert(entry)
            return entry.entityID
        }
        let due = [
            insertEntry(owner: owner),
            insertEntry(.exercise, .failed, owner: owner, nextAttemptAt: now),
        ]
        let kept = [
            insertEntry(owner: "issuer|owner_b"),
            insertEntry(owner: nil),
            insertEntry(.seedMetadata, owner: owner),
            insertEntry(.exercise, .blocked, owner: owner),
            insertEntry(.exercise, .completed, owner: owner),
            insertEntry(.exercise, .failed, owner: owner, nextAttemptAt: now.addingTimeInterval(1)),
        ]
        try context.save()

        let client = FakeSyncClient()
        try await SyncCoordinator(client: client, clock: { now }).run(ownerTokenIdentifier: owner, context: context)

        XCTAssertEqual(client.tombstones.map(\.1), due)
        XCTAssertEqual(Set(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).map(\.entityID)), Set(kept))
    }

    func testRecordQueuedDuringAnUploadIsSentByTheNextRun() async throws {
        let owner = "issuer|owner_a"
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        context.insert(SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        ))
        func queueExercise(_ name: String) throws -> String {
            let exercise = Exercise(
                name: name, category: .strength, equipment: .barbell, primaryMuscle: "Back",
                syncOwnerTokenIdentifier: owner
            )
            context.insert(exercise)
            try SyncOutboxRecorder().recordCreate(
                entityKind: .exercise, entityID: exercise.id, ownerTokenIdentifier: owner, context: context, now: .now
            )
            try context.save()
            return exercise.id.uuidString.lowercased()
        }
        let first = try queueExercise("First")
        var second: String?
        let client = FakeSyncClient()
        client.whileExerciseUploadInFlight = {
            if second == nil { second = try? queueExercise("Second") }
        }
        let coordinator = SyncCoordinator(client: client)

        try await coordinator.run(ownerTokenIdentifier: owner, context: context)
        XCTAssertEqual(client.upsertedExercises.map(\.clientId), [first])

        try await coordinator.run(ownerTokenIdentifier: owner, context: context)
        XCTAssertEqual(client.upsertedExercises.map(\.clientId), [first, try XCTUnwrap(second)])
        XCTAssertTrue(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).isEmpty)
    }
}

final class FakeSyncClient: SyncClient, @unchecked Sendable {
    var upsertedSettings: [UserSettingsSyncPayload] = []
    var upsertedExercises: [ExerciseSyncPayload] = []
    var upsertedWorkoutSessions: [WorkoutSessionSyncPayload] = []
    var upsertedLoggedExercises: [LoggedExerciseSyncPayload] = []
    var upsertedLoggedSets: [LoggedSetSyncPayload] = []
    var upsertedWorkoutTemplates: [WorkoutTemplateSyncPayload] = []
    var workoutTemplateMutationResults: [SyncMutationResult] = []
    var operationLog: [String] = []
    var tombstones: [(SyncEntityKind, UUID, Date)] = []
    var fetchRequests: [(cursors: SyncChangeCursors, limit: Int)] = []
    var userSettingsMutationResults: [SyncMutationResult] = []
    var exerciseMutationResults: [SyncMutationResult] = []
    var workoutSessionMutationResults: [SyncMutationResult] = []
    var loggedExerciseMutationResults: [SyncMutationResult] = []
    var loggedSetMutationResults: [SyncMutationResult] = []
    var tombstoneResults: [SyncMutationResult] = []
    var fetchResponses: [SyncFetchChangesResponse] = []
    var deleteAccountDataCallCount = 0
    var deleteAccountDataTokens: [UUID] = []
    var deleteAccountDataError: Error?
    var deleteAccountDataResult = AccountDataDeletionResult(
        status: "deleted",
        deletedCounts: AccountDataDeletionCounts(
            loggedSets: 0,
            loggedExercises: 0,
            workoutSessions: 0,
            exercises: 0,
            userSettings: 0
        )
    )
    var cancelAccountDeletionCallCount = 0
    var cancelAccountDeletionTokens: [UUID] = []
    var cancelAccountDeletionError: Error?
    var cancelAccountDeletionResult = AccountDeletionCancellationResult(
        status: "cancelled"
    )
    var fetchResponse = SyncFetchChangesResponse(
        userSettings: [],
        exercises: [],
        workoutSessions: [],
        loggedExercises: [],
        loggedSets: [],
        cursors: SyncChangeCursors(userSettings: 0, exercises: 0),
        hasMore: SyncHasMore(userSettings: false, exercises: false)
    )
    var onFetchChanges: (() -> Void)?
    var onUpsertExercise: ((ExerciseSyncPayload) throws -> Void)?
    var onUpsertLoggedExercise: ((LoggedExerciseSyncPayload) throws -> Void)?
    var onUpsertLoggedSet: ((LoggedSetSyncPayload) throws -> Void)?
    var onUpsertWorkoutSession: ((WorkoutSessionSyncPayload) throws -> Void)?
    /// Runs on the main actor while an exercise upload is in flight, as a
    /// local edit can.
    var whileExerciseUploadInFlight: (@MainActor @Sendable () -> Void)?
    var whileLoggedExerciseUploadInFlight: (@MainActor @Sendable () -> Void)?
    var onTombstone: ((SyncEntityKind, UUID) throws -> Void)?
    var error: Error?
    var fetchError: Error?

    func upsertUserSettings(_ record: UserSettingsSyncPayload) async throws -> SyncMutationResult {
        if let error { throw error }
        upsertedSettings.append(record)
        if !userSettingsMutationResults.isEmpty {
            return userSettingsMutationResults.removeFirst()
        }
        return SyncMutationResult(status: "updated", serverUpdatedAt: 1)
    }

    func upsertExercise(_ record: ExerciseSyncPayload) async throws -> SyncMutationResult {
        if let error { throw error }
        try onUpsertExercise?(record)
        if let whileExerciseUploadInFlight {
            await whileExerciseUploadInFlight()
        }
        upsertedExercises.append(record)
        if !exerciseMutationResults.isEmpty {
            return exerciseMutationResults.removeFirst()
        }
        return SyncMutationResult(status: "updated", serverUpdatedAt: 1)
    }

    func upsertWorkoutSession(_ record: WorkoutSessionSyncPayload) async throws -> SyncMutationResult {
        if let error { throw error }
        try onUpsertWorkoutSession?(record)
        operationLog.append("upsertWorkoutSession:\(record.clientId)")
        upsertedWorkoutSessions.append(record)
        if !workoutSessionMutationResults.isEmpty {
            return workoutSessionMutationResults.removeFirst()
        }
        return SyncMutationResult(status: "updated", serverUpdatedAt: 1)
    }

    func upsertLoggedExercise(_ record: LoggedExerciseSyncPayload) async throws -> SyncMutationResult {
        if let error { throw error }
        try onUpsertLoggedExercise?(record)
        if let whileLoggedExerciseUploadInFlight {
            await whileLoggedExerciseUploadInFlight()
        }
        operationLog.append("upsertLoggedExercise:\(record.clientId)")
        upsertedLoggedExercises.append(record)
        if !loggedExerciseMutationResults.isEmpty {
            return loggedExerciseMutationResults.removeFirst()
        }
        return SyncMutationResult(status: "updated", serverUpdatedAt: 1)
    }

    func upsertWorkoutTemplate(_ record: WorkoutTemplateSyncPayload) async throws -> SyncMutationResult {
        if let error { throw error }
        operationLog.append("upsertWorkoutTemplate:\(record.clientId)")
        upsertedWorkoutTemplates.append(record)
        if !workoutTemplateMutationResults.isEmpty {
            return workoutTemplateMutationResults.removeFirst()
        }
        return SyncMutationResult(status: "updated", serverUpdatedAt: 1)
    }

    func upsertLoggedSet(_ record: LoggedSetSyncPayload) async throws -> SyncMutationResult {
        if let error { throw error }
        try onUpsertLoggedSet?(record)
        operationLog.append("upsertLoggedSet:\(record.clientId)")
        upsertedLoggedSets.append(record)
        if !loggedSetMutationResults.isEmpty {
            return loggedSetMutationResults.removeFirst()
        }
        return SyncMutationResult(status: "updated", serverUpdatedAt: 1)
    }

    func tombstone(entityKind: SyncEntityKind, clientId: UUID, deletedAt: Date) async throws -> SyncMutationResult {
        if let error { throw error }
        try onTombstone?(entityKind, clientId)
        tombstones.append((entityKind, clientId, deletedAt))
        if !tombstoneResults.isEmpty {
            return tombstoneResults.removeFirst()
        }
        return SyncMutationResult(status: "tombstoned", serverUpdatedAt: 1)
    }

    func fetchChanges(cursors: SyncChangeCursors, limit: Int) async throws -> SyncFetchChangesResponse {
        if let fetchError { throw fetchError }
        fetchRequests.append((cursors, limit))
        onFetchChanges?()
        if !fetchResponses.isEmpty {
            return fetchResponses.removeFirst()
        }
        return fetchResponse
    }

    func deleteAccountData(cancellationToken: UUID) async throws -> AccountDataDeletionResult {
        deleteAccountDataCallCount += 1
        deleteAccountDataTokens.append(cancellationToken)
        operationLog.append("deleteAccountData")
        if let deleteAccountDataError { throw deleteAccountDataError }
        if let error { throw error }
        return deleteAccountDataResult
    }

    func cancelAccountDeletion(cancellationToken: UUID) async throws -> AccountDeletionCancellationResult {
        cancelAccountDeletionCallCount += 1
        cancelAccountDeletionTokens.append(cancellationToken)
        operationLog.append("cancelAccountDeletion")
        if let cancelAccountDeletionError { throw cancelAccountDeletionError }
        if let error { throw error }
        return cancelAccountDeletionResult
    }
}
