import Foundation
import Observation
import SwiftData
import XCTest
@testable import BarosCore

/// A pull downloads a large page and applies it a few rows at a time, giving
/// the UI a turn in between. These cover what can go wrong in that gap, and
/// rows that land in different chunks of one download.
@MainActor
final class SyncPulledPageTests: XCTestCase {
    private let owner = "issuer|owner_a"

    func testCancelledPullResumesAfterTheRowsItApplied() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let client = makeClient(Feed(sessions: (1 ... 5).map { session($0, version: Double($0)) }))

        try await pull(client, context, afterFirstChunk: { $0.cancel() }, expectCancellation: true)

        XCTAssertEqual(try titles(context), ["Workout 1", "Workout 2"])
        XCTAssertEqual(try cursorState(context).workoutSessionsCursor, 2)

        try await pull(client, context)

        XCTAssertEqual(client.fetchRequests.map(\.cursors.workoutSessions), [0, 2])
        XCTAssertEqual(try titles(context), (1 ... 5).map { "Workout \($0)" })
        XCTAssertEqual(try cursorState(context).workoutSessionsCursor, 5)
    }

    func testLocalEditBetweenChunksIsKeptAndPushed() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        context.insert(SyncCursorState(
            ownerTokenIdentifier: owner,
            hasBootstrappedSettingsExercises: true,
            hasBootstrappedWorkoutGraph: true
        ))
        let edited = WorkoutSession(id: id(4), title: "Synced", startedAt: .now, status: .completed, source: .blank, syncOwnerTokenIdentifier: owner)
        context.insert(edited)
        try context.save()
        let client = makeClient(Feed(sessions: (1 ... 4).map { session($0, version: Double($0)) }))
        let owner = owner

        try await pull(client, context, afterFirstChunk: { _ in
            edited.title = "Edited here"
            edited.stampEdit(now: afterFixtureCreation(0))
            try SyncOutboxRecorder().recordUpdate(
                entityKind: .workoutSession,
                entityID: edited.id,
                ownerTokenIdentifier: owner,
                context: context,
                now: afterFixtureCreation(0)
            )
            try context.save()
        })

        XCTAssertEqual(client.upsertedWorkoutSessions.map(\.title), ["Edited here"])
    }

    func testLocalDataResetBetweenChunksLeavesNoPulledRows() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let client = makeClient(Feed(sessions: (1 ... 5).map { session($0, version: Double($0)) }))

        try await pull(client, context, afterFirstChunk: { run in
            run.cancel()
            try LocalDataResetService().reset(context: context)
        }, expectCancellation: true)

        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<WorkoutSession>()), 0)
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<SyncCursorState>()), 0)
    }

    func testLocalDataResetDuringADownloadLeavesNoPulledRows() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let feed = Feed(sessions: [session(1, version: 1)])
        let client = FakeSyncClient()
        // The server's answer still arrives after the run is cancelled.
        client.respondToFetch = { cursors in
            withUnsafeCurrentTask { $0?.cancel() }
            await MainActor.run {
                do { try LocalDataResetService().reset(context: container.mainContext) } catch { XCTFail("\(error)") }
            }
            return feed.page(after: cursors)
        }

        try await pull(client, context, expectCancellation: true)

        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<WorkoutSession>()), 0)
    }

    /// An edited workout moves to the end of the feed, behind its own children.
    func testChildrenWaitForAParentInALaterChunkOfTheSameDownload() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let client = makeClient(Feed(
            sessions: (1 ... 5).map { session($0, version: 20 + Double($0)) },
            loggedExercises: (1 ... 5).map { loggedExercise(10 + $0, in: 6 - $0, version: 10 + Double($0)) },
            loggedSets: (1 ... 5).map { loggedSet(20 + $0, in: 16 - $0, version: Double($0)) }
        ))

        try await pull(client, context)

        XCTAssertEqual(client.fetchRequests.map(\.limit), [500])
        let sets = try context.fetch(FetchDescriptor<LoggedSet>())
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: sets.map { ($0.id, $0.loggedExercise?.session?.id) }),
            Dictionary(uniqueKeysWithValues: (1 ... 5).map { (id(20 + $0), id($0)) })
        )
        let state = try cursorState(context)
        XCTAssertEqual(state.workoutSessionsCursor, 25)
        XCTAssertEqual(state.loggedExercisesCursor, 15)
        XCTAssertEqual(state.loggedSetsCursor, 5)
    }

    func testARowSentMoreThanOnceStaysOneRowWithItsLatestContent() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let client = makeClient(Feed(
            sessions: [session(1, version: 1)],
            loggedExercises: [loggedExercise(11, in: 1, version: 2)],
            // Each pair shares a chunk; the last row comes in another.
            loggedSets: [
                loggedSet(21, in: 11, reps: 1, version: 3),
                loggedSet(21, in: 11, reps: 2, version: 4),
                loggedSet(22, in: 11, reps: 9, version: 5),
                loggedSet(22, in: 11, reps: 9, deletedAt: 6, version: 6),
                loggedSet(21, in: 11, reps: 3, version: 7),
            ]
        ))

        try await pull(client, context)

        let sets = try context.fetch(FetchDescriptor<LoggedSet>(sortBy: [SortDescriptor(\.reps)]))
        XCTAssertEqual(sets.map(\.id), [id(21), id(22)])
        XCTAssertEqual(sets.map(\.reps), [3, 9])
        XCTAssertEqual(sets.map { $0.deletedAt != nil }, [false, true])
        XCTAssertEqual(try XCTUnwrap(context.fetch(FetchDescriptor<LoggedExercise>()).first).sets.count, 2)
    }

    func testRowsSharingAVersionAreNotSkippedAtAChunkBoundary() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let client = makeClient(Feed(sessions: [
            session(1, version: 1), session(2, version: 2), session(3, version: 2), session(4, version: 3),
        ]))

        try await pull(client, context)

        XCTAssertEqual(try titles(context), (1 ... 4).map { "Workout \($0)" })
    }

    func testAnOpenWorkoutIsToldAboutRowsAPullAdds() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let feed = Feed(
            sessions: [session(1, version: 1)],
            loggedExercises: [loggedExercise(11, in: 1, version: 2)],
            loggedSets: [loggedSet(21, in: 11, version: 3)]
        )
        try await pull(makeClient(feed), context)
        let open = try XCTUnwrap(context.fetch(FetchDescriptor<WorkoutSession>()).first)
        let openExercise = try XCTUnwrap(open.loggedExercises.first)
        let exercisesChanged = expectation(description: "loggedExercises changed")
        let setsChanged = expectation(description: "sets changed")
        withObservationTracking { XCTAssertEqual(open.loggedExercises.count, 1) } onChange: { exercisesChanged.fulfill() }
        withObservationTracking { XCTAssertEqual(openExercise.sets.count, 1) } onChange: { setsChanged.fulfill() }
        var added = feed
        added.loggedExercises.append(loggedExercise(12, in: 1, version: 4))
        added.loggedSets.append(loggedSet(22, in: 11, version: 5))

        try await pull(makeClient(added), context)

        await fulfillment(of: [exercisesChanged, setsChanged], timeout: 0)
        XCTAssertEqual(open.loggedExercises.count, 2)
        XCTAssertEqual(openExercise.sets.count, 2)
    }

    // MARK: Helpers

    /// The account's change feed, paged by cursor as `convex/sync.ts` does.
    private struct Feed: Sendable {
        var sessions: [WorkoutSessionSyncRecord] = []
        var loggedExercises: [LoggedExerciseSyncRecord] = []
        var loggedSets: [LoggedSetSyncRecord] = []

        func page(after cursors: SyncChangeCursors) -> SyncFetchChangesResponse {
            let sessions = sessions.filter { $0.serverUpdatedAt > cursors.workoutSessions }
            let loggedExercises = loggedExercises.filter { $0.serverUpdatedAt > cursors.loggedExercises }
            let loggedSets = loggedSets.filter { $0.serverUpdatedAt > cursors.loggedSets }
            return SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: sessions,
                loggedExercises: loggedExercises,
                loggedSets: loggedSets,
                cursors: SyncChangeCursors(
                    userSettings: 0,
                    exercises: 0,
                    workoutSessions: sessions.last?.serverUpdatedAt ?? cursors.workoutSessions,
                    loggedExercises: loggedExercises.last?.serverUpdatedAt ?? cursors.loggedExercises,
                    loggedSets: loggedSets.last?.serverUpdatedAt ?? cursors.loggedSets
                ),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        }
    }

    private func makeClient(_ feed: Feed) -> FakeSyncClient {
        let client = FakeSyncClient()
        client.respondToFetch = { feed.page(after: $0) }
        return client
    }

    /// Runs one sync that applies two rows of each kind at a time.
    /// `afterFirstChunk` runs once, when the pull first gives up the main
    /// actor with workouts saved, as a tap would.
    private func pull(
        _ client: FakeSyncClient,
        _ context: ModelContext,
        afterFirstChunk: (@MainActor (Task<Void, any Error>) throws -> Void)? = nil,
        expectCancellation: Bool = false
    ) async throws {
        let owner = owner
        var isFinished = false
        let run = Task { @MainActor in
            defer { isFinished = true }
            _ = try await SyncCoordinator(client: client, pullApplyLimit: 2).run(ownerTokenIdentifier: owner, context: context)
        }
        if let afterFirstChunk {
            while !isFinished, try cursorState(context).workoutSessionsCursor == 0 {
                await Task.yield()
            }
            XCTAssertFalse(isFinished, "The pull never gave up the main actor between chunks")
            try afterFirstChunk(run)
        }
        do {
            try await run.value
            XCTAssertFalse(expectCancellation, "Expected the run to stop")
        } catch is CancellationError {
            XCTAssertTrue(expectCancellation, "The run was cancelled")
        }
    }

    private func cursorState(_ context: ModelContext) throws -> SyncCursorState {
        try SyncCursorState.state(for: owner, context: context)
    }

    private func titles(_ context: ModelContext) throws -> [String] {
        try context.fetch(FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.title)])).map(\.title)
    }

    private func id(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number))!
    }

    private func clientId(_ number: Int) -> String {
        id(number).uuidString.lowercased()
    }

    private func session(_ number: Int, version: Double) -> WorkoutSessionSyncRecord {
        WorkoutSessionSyncRecord(
            clientId: clientId(number), createdAt: 1, updatedAt: version, deletedAt: nil, serverUpdatedAt: version,
            title: "Workout \(number)", startedAt: 100, endedAt: 200, durationSeconds: 100, notes: "",
            referenceNotes: nil, statusRaw: "completed", sourceRaw: "blank", sourceSessionID: nil, healthLinkID: nil
        )
    }

    private func loggedExercise(_ number: Int, in session: Int, version: Double) -> LoggedExerciseSyncRecord {
        LoggedExerciseSyncRecord(
            clientId: clientId(number), createdAt: 1, updatedAt: version, deletedAt: nil, serverUpdatedAt: version,
            sessionClientId: clientId(session), exerciseClientId: nil, orderIndex: number,
            exerciseSnapshotName: "Bench Press", exerciseSnapshotEquipmentRaw: "barbell",
            exerciseSnapshotPrimaryMuscleGroupRaw: "chest", hasSnapshotMetadata: true, notes: "",
            referenceNotes: nil, sourceLoggedExerciseID: nil
        )
    }

    private func loggedSet(_ number: Int, in loggedExercise: Int, reps: Int = 5, deletedAt: Double? = nil, version: Double) -> LoggedSetSyncRecord {
        LoggedSetSyncRecord(
            clientId: clientId(number), createdAt: 1, updatedAt: version, deletedAt: deletedAt, serverUpdatedAt: version,
            loggedExerciseClientId: clientId(loggedExercise), orderIndex: number, weight: 100, reps: reps, rpe: nil,
            kindRaw: "working", isCompleted: true, completedAt: nil, notes: "", healthLinkID: nil, sourceLoggedSetID: nil
        )
    }
}
