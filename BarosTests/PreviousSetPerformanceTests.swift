import SwiftData
import XCTest
@testable import Baros
@testable import BarosCore

@MainActor
final class PreviousSetPerformanceTests: XCTestCase {
    func testCacheSaveChangesExtractsSwiftDataIdentifiers() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let session = WorkoutSession(
            title: "Active",
            startedAt: .now,
            status: .active,
            source: .blank
        )
        let notificationCapture = NotificationCapture()
        let observer = NotificationCenter.default.addObserver(
            forName: ModelContext.didSave,
            object: context,
            queue: nil
        ) { notificationCapture.store($0) }
        defer { NotificationCenter.default.removeObserver(observer) }

        context.insert(session)
        try context.save()

        let insertedChanges = PreviousSetsCacheSaveChanges(
            notification: try XCTUnwrap(notificationCapture.take())
        )
        XCTAssertTrue(insertedChanges.insertedIDs.contains(session.persistentModelID))

        session.title = "Updated"
        try context.save()

        let updatedChanges = PreviousSetsCacheSaveChanges(
            notification: try XCTUnwrap(notificationCapture.take())
        )
        XCTAssertTrue(updatedChanges.updatedIDs.contains(session.persistentModelID))
    }

    func testLoaderDoesNotFetchHistoryForSyncBookkeepingSaves() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        context.autosaveEnabled = false
        let active = WorkoutSession(title: "Active", startedAt: .now, status: .active, source: .blank)
        context.insert(active)
        try context.save()
        var lookupCount = 0
        let cache = PreviousSetsCacheLoaderCache { session, owner, context in
            lookupCount += 1
            return try PreviousSetPerformance.lastCompletedSetsByExerciseID(
                in: session, ownerTokenIdentifier: owner, context: context
            )
        }
        cache.reload(session: active, context: context, ownerTokenIdentifier: nil, onUpdate: { _ in })
        XCTAssertEqual(lookupCount, 1)

        let outbox = SyncOutboxEntry(entityKind: .loggedSet, entityID: UUID(), operation: .create, now: .now)
        let cursor = SyncCursorState(ownerTokenIdentifier: "owner")
        let insertion = try captureSave(in: context) {
            context.insert(outbox)
            context.insert(cursor)
        }
        XCTAssertTrue(PreviousSetsCacheSaveChanges(notification: insertion).containsOnlySyncBookkeeping)
        cache.reloadIfNeeded(after: insertion, session: active, context: context, ownerTokenIdentifier: nil,
                             onUpdate: { _ in })

        let update = try captureSave(in: context) {
            cursor.loggedSetsCursor = 123
            outbox.status = .failed
        }
        cache.reloadIfNeeded(after: update, session: active, context: context, ownerTokenIdentifier: nil,
                             onUpdate: { _ in })
        let deletion = try captureSave(in: context) { context.delete(outbox) }
        cache.reloadIfNeeded(after: deletion, session: active, context: context, ownerTokenIdentifier: nil,
                             onUpdate: { _ in })
        XCTAssertEqual(lookupCount, 1, "Bookkeeping insert/update/delete must not look up history")
    }

    func testLoaderRetainsMixedSaveAndRemoteChildInvalidation() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        context.autosaveEnabled = false
        let exercise = Exercise(name: "Bench", category: .strength, equipment: .barbell, primaryMuscleGroup: .chest)
        context.insert(exercise)
        try insertCompletedSession(startedAt: Date(timeIntervalSince1970: 100), exercise: exercise, sets: [(135, 10)], in: context)
        let active = WorkoutSession(title: "Active", startedAt: .now, status: .active, source: .blank)
        let activeExercise = LoggedExercise(orderIndex: 0, exercise: exercise)
        active.loggedExercises.append(activeExercise)
        context.insert(active)
        try context.save()
        let historical = try XCTUnwrap(try context.fetch(FetchDescriptor<WorkoutSession>()).first { $0.status == .completed })
        let historicalSet = try XCTUnwrap(historical.sortedLoggedExercises.first?.sortedSets.first)
        let parentUpdatedAt = historical.updatedAt
        var lookupCount = 0
        var previous: [UUID: [PreviousSetPerformance]] = [:]
        let cache = PreviousSetsCacheLoaderCache { session, owner, context in
            lookupCount += 1
            return try PreviousSetPerformance.lastCompletedSetsByExerciseID(
                in: session, ownerTokenIdentifier: owner, context: context
            )
        }
        cache.reload(session: active, context: context, ownerTokenIdentifier: nil, onUpdate: { previous = $0 })
        XCTAssertEqual(previous[activeExercise.id]?.first?.weight, 135)

        let mixedSave = try captureSave(in: context) {
            historicalSet.weight = 155
            context.insert(SyncCursorState(ownerTokenIdentifier: "owner"))
        }
        XCTAssertFalse(PreviousSetsCacheSaveChanges(notification: mixedSave).containsOnlySyncBookkeeping)
        cache.reloadIfNeeded(after: mixedSave, session: active, context: context, ownerTokenIdentifier: nil,
                             onUpdate: { previous = $0 })
        XCTAssertEqual(lookupCount, 2)
        XCTAssertEqual(historical.updatedAt, parentUpdatedAt)
        XCTAssertEqual(previous[activeExercise.id]?.first?.weight, 155, "A set-only edit must show at once")

        let fullInvalidation = Notification(name: ModelContext.didSave, object: context, userInfo: [
            ModelContext.NotificationKey.updatedIdentifiers.rawValue: [historicalSet.persistentModelID],
            ModelContext.NotificationKey.invalidatedAllIdentifiers.rawValue: true,
        ])
        cache.reloadIfNeeded(after: fullInvalidation, session: active, context: context, ownerTokenIdentifier: nil,
                             onUpdate: { previous = $0 })
        XCTAssertEqual(lookupCount, 3)
    }

    func testLoaderAcceptsSameContainerSavesAndIgnoresOtherContainers() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let active = WorkoutSession(title: "Active", startedAt: .now, status: .active, source: .blank)
        context.insert(active)
        try context.save()
        var lookupCount = 0
        let cache = PreviousSetsCacheLoaderCache { session, owner, context in
            lookupCount += 1
            return try PreviousSetPerformance.lastCompletedSetsByExerciseID(
                in: session, ownerTokenIdentifier: owner, context: context
            )
        }
        cache.reload(session: active, context: context, ownerTokenIdentifier: nil, onUpdate: { _ in })
        let otherContainer = try SwiftDataTestSupport.makeInMemoryContainer()
        let unrelated = try captureSave(in: otherContainer.mainContext) {
            otherContainer.mainContext.insert(WorkoutSession(title: "Other", startedAt: .now, status: .completed, source: .blank))
        }
        cache.reloadIfNeeded(after: unrelated, session: active, context: context, ownerTokenIdentifier: nil,
                             onUpdate: { _ in })
        XCTAssertEqual(lookupCount, 1)

        let sibling = ModelContext(container)
        let related = try captureSave(in: sibling) {
            sibling.insert(WorkoutSession(title: "History", startedAt: .now, status: .completed, source: .blank))
        }
        cache.reloadIfNeeded(after: related, session: active, context: context, ownerTokenIdentifier: nil,
                             onUpdate: { _ in })
        XCTAssertEqual(lookupCount, 2)
    }

    func testLoaderUpdatesOnlyWhenTheAnswerChangesAndStopsAfterFinishing() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        context.autosaveEnabled = false
        let exercise = Exercise(name: "Bench", category: .strength, equipment: .barbell, primaryMuscleGroup: .chest)
        context.insert(exercise)
        try insertCompletedSession(startedAt: Date(timeIntervalSince1970: 100), exercise: exercise, sets: [(135, 10)], in: context)
        let engine = ActiveWorkoutEngine()
        let active = try engine.startBlankWorkout(context: context)
        let logged = try XCTUnwrap(try engine.addExercises([exercise], to: active, context: context).first)
        var lookupCount = 0
        var updates: [[UUID: [PreviousSetPerformance]]] = []
        let cache = PreviousSetsCacheLoaderCache { session, owner, context in
            lookupCount += 1
            return try PreviousSetPerformance.lastCompletedSetsByExerciseID(
                in: session, ownerTokenIdentifier: owner, context: context
            )
        }
        func reload(after save: Notification) {
            cache.reloadIfNeeded(after: save, session: active, context: context, ownerTokenIdentifier: nil,
                                 onUpdate: { updates.append($0) })
        }
        cache.reload(session: active, context: context, ownerTokenIdentifier: nil, onUpdate: { updates.append($0) })
        XCTAssertEqual(updates.map { $0[logged.id]?.map(\.weight) }, [[135]])

        let added = try captureSave(in: context) { try engine.addSet(to: logged, context: context) }
        reload(after: added)
        XCTAssertEqual(lookupCount, 2)
        XCTAssertEqual(updates.count, 1, "An added set doesn't change the previous sets")

        logged.sortedSets[0].weight = 500
        logged.sortedSets[0].isCompleted = true
        let finished = try captureSave(in: context) { try engine.finishWorkout(active, context: context) }
        reload(after: finished)
        XCTAssertEqual(lookupCount, 2, "A finished workout has no previous sets to show")
        XCTAssertEqual(updates.count, 1)
    }

    private func captureSave(in context: ModelContext, changes: () throws -> Void) throws -> Notification {
        let capture = NotificationCapture()
        let observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: context, queue: nil) {
            capture.store($0)
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        try changes()
        if context.hasChanges { try context.save() }
        return try XCTUnwrap(capture.take())
    }

    private func insertCompletedSession(
        startedAt: Date,
        exercise: Exercise,
        sets: [(Double, Int)],
        in context: ModelContext
    ) throws {
        let session = WorkoutSession(title: "Past", startedAt: startedAt, status: .completed, source: .blank)
        let logged = LoggedExercise(orderIndex: 0, exercise: exercise)
        session.loggedExercises.append(logged)
        context.insert(session)
        context.insert(logged)

        for (index, pair) in sets.enumerated() {
            let set = LoggedSet(
                orderIndex: index,
                weight: pair.0,
                reps: pair.1,
                kind: .working,
                isCompleted: true,
                completedAt: startedAt
            )
            logged.sets.append(set)
            context.insert(set)
        }
        try context.save()
    }
}

private final class NotificationCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var notification: Notification?

    func store(_ notification: Notification) {
        lock.withLock {
            self.notification = notification
        }
    }

    func take() -> Notification? {
        lock.withLock {
            defer { notification = nil }
            return notification
        }
    }
}
