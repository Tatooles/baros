import SwiftData
import XCTest
@testable import BarosCore

@MainActor
final class ExerciseQuickHistoryStateTests: XCTestCase {
    private let owner = "issuer|history_owner"
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }

    override func setUp() async throws {
        container = try SwiftDataTestSupport.makeInMemoryContainer()
    }

    override func tearDown() async throws {
        container = nil
    }

    func testReloadsOnlyWhenASaveChangesCompletedHistory() async throws {
        let set = LoggedSet(orderIndex: 0, weight: 185, reps: 5, isCompleted: true)
        let loggedExercise = LoggedExercise(orderIndex: 0, exerciseSnapshotName: "Bench Press", sets: [set])
        let session = WorkoutSession(
            title: "Push",
            startedAt: Date(timeIntervalSince1970: 100),
            status: .completed,
            source: .blank,
            syncOwnerTokenIdentifier: owner,
            loggedExercises: [loggedExercise]
        )
        context.insert(session)
        try context.save()
        let saves = SaveNotificationCapture(context: context)
        var loadCount = 0
        let state = ExerciseQuickHistoryState { route, ownerTokenIdentifier, context in
            loadCount += 1
            return try ExerciseHistoryPerformances.fetch(
                for: route,
                ownerTokenIdentifier: ownerTokenIdentifier,
                in: context
            )
        }
        func weights(of route: ExerciseHistoryRoute) -> [[Double?]] {
            saves.takeAll().forEach { state.recordSave($0, in: context) }
            let history = state.history(for: route, ownerTokenIdentifier: owner, in: context)
            return history?.performances.groups.map { $0.setEntries.map(\.set.weight) } ?? []
        }
        let route = ExerciseHistoryRoute(loggedExercise: loggedExercise)
        XCTAssertEqual(weights(of: route), [[185]])
        XCTAssertEqual(weights(of: route), [[185]])
        XCTAssertEqual(loadCount, 1, "A re-render reuses the loaded history")

        let activeSet = LoggedSet(orderIndex: 0, weight: 200, reps: 5, isCompleted: true)
        let activeSession = WorkoutSession(
            title: "Now",
            startedAt: Date(timeIntervalSince1970: 200),
            status: .active,
            source: .blank,
            syncOwnerTokenIdentifier: owner,
            loggedExercises: [LoggedExercise(orderIndex: 0, exerciseSnapshotName: "Bench Press", sets: [activeSet])]
        )
        context.insert(activeSession)
        try context.save()
        XCTAssertEqual(weights(of: route), [[185]])

        let loadCountBeforeLogging = loadCount
        activeSet.weight = 205
        try context.save()
        XCTAssertEqual(weights(of: route), [[185]])
        XCTAssertEqual(loadCount, loadCountBeforeLogging, "Logging a set in the active workout keeps the loaded history")

        activeSession.status = .completed
        try context.save()
        XCTAssertEqual(weights(of: route), [[205], [185]], "Finished workout")

        var draft = CompletedWorkoutEditDraft(session: session)
        draft.exercises[0].sets[0].weight = 190
        try WorkoutHistoryMutationService().saveCompletedWorkoutEdit(
            draft,
            for: session,
            ownerTokenIdentifier: owner,
            context: context
        )
        XCTAssertEqual(weights(of: route), [[205], [190]], "Edited workout")

        try WorkoutHistoryMutationService().deleteWorkoutHistory(
            activeSession,
            ownerTokenIdentifier: owner,
            context: context
        )
        XCTAssertEqual(weights(of: route), [[190]], "Deleted workout")

        try await pullCompletedSet(into: loggedExercise)
        XCTAssertEqual(weights(of: route).first?.count, 2, "Set pulled by sync")

        context.insert(WorkoutSession(
            title: "Pulled",
            startedAt: Date(timeIntervalSince1970: 300),
            status: .completed,
            source: .blank,
            syncOwnerTokenIdentifier: owner,
            loggedExercises: [
                LoggedExercise(
                    orderIndex: 0,
                    exerciseSnapshotName: "Bench Press",
                    sets: [LoggedSet(orderIndex: 0, weight: 215, reps: 5, isCompleted: true)]
                )
            ]
        ))
        try context.save()
        XCTAssertEqual(weights(of: route).first, [215], "Workout inserted already completed")
    }

    func testRemembersThatAnExerciseHasNoHistory() throws {
        var loadCount = 0
        let state = ExerciseQuickHistoryState { _, _, _ in
            loadCount += 1
            return nil
        }
        let route = ExerciseHistoryRoute(loggedExercise: LoggedExercise(orderIndex: 0, exerciseSnapshotName: "New"))

        for _ in 0..<3 {
            XCTAssertNil(state.history(for: route, ownerTokenIdentifier: nil, in: context))
        }
        XCTAssertEqual(loadCount, 1)
    }

    private func pullCompletedSet(into loggedExercise: LoggedExercise) async throws {
        let client = FakeSyncClient()
        client.fetchResponses = [
            SyncFetchChangesResponse(
                userSettings: [],
                exercises: [],
                workoutSessions: [],
                loggedExercises: [],
                loggedSets: [
                    LoggedSetSyncRecord(
                        clientId: UUID().uuidString.lowercased(),
                        createdAt: 10,
                        updatedAt: 20,
                        deletedAt: nil,
                        serverUpdatedAt: 50,
                        loggedExerciseClientId: loggedExercise.id.uuidString.lowercased(),
                        orderIndex: 1,
                        weight: 185,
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
                cursors: SyncChangeCursors(userSettings: 0, exercises: 0, loggedSets: 50),
                hasMore: SyncHasMore(userSettings: false, exercises: false)
            )
        ]
        try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)
    }

    private final class SaveNotificationCapture: @unchecked Sendable {
        private let lock = NSLock()
        private var notifications: [Notification] = []
        private var observer: NSObjectProtocol?

        init(context: ModelContext) {
            observer = NotificationCenter.default.addObserver(
                forName: ModelContext.didSave,
                object: context,
                queue: nil
            ) { [weak self] notification in
                guard let self else { return }
                lock.withLock { notifications.append(notification) }
            }
        }

        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        func takeAll() -> [Notification] {
            lock.withLock {
                defer { notifications.removeAll() }
                return notifications
            }
        }
    }
}
