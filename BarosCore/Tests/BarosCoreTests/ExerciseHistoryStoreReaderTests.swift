import CoreData
import Foundation
import SwiftData
import XCTest
@testable import BarosCore

/// The reader names entities and attributes as strings, and a name that no longer
/// matches makes it fall back to the walk without a word. Requiring entries here
/// makes a rename fail these tests instead.
@MainActor
final class ExerciseHistoryStoreReaderTests: XCTestCase {
    private let owner = "issuer|history_reader_owner"
    private var directory: URL!
    private var storeURL: URL { directory.appendingPathComponent("Baros.store") }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testMatchesTheModelWalkOnMessyHistory() throws {
        try seedMessyHistory()
        let context = try openStore()
        let sessions = try fetchSessions(in: context)
        let exercises = try context.fetch(FetchDescriptor<Exercise>())

        for viewer in [owner, "issuer|someone_else", nil] {
            let visible = WorkoutSession.visibleCompletedSessions(from: sessions, ownerTokenIdentifier: viewer)
            let read = try XCTUnwrap(ExerciseHistoryStoreReader.entries(for: visible))
            let walked = ExerciseHistorySummary.walkedEntries(from: visible)

            XCTAssertFalse(walked.isEmpty)
            XCTAssertEqual(read, walked)
            XCTAssertEqual(
                ExerciseHistorySummary.makeResolvedHistory(
                    from: sessions, exercises: exercises, ownerTokenIdentifier: viewer
                ).summaries,
                ExerciseHistorySummary.makeIndex(from: walked).resolved(
                    for: ExerciseHistoryVisibilityScope(exercises: exercises, ownerTokenIdentifier: viewer)
                ).summaries
            )
        }
    }

    func testLeavesUnsavedHistoryToTheWalkUntilItIsSaved() throws {
        let edits: [(String, (WorkoutSession, ModelContext) throws -> Void)] = [
            ("uncheck a set", { session, _ in session.sortedLoggedExercises[0].sets[0].isCompleted = false }),
            ("tombstone a set", { session, _ in session.sortedLoggedExercises[0].sets[0].deletedAt = .now }),
            ("add a set", { session, _ in
                session.sortedLoggedExercises[0].sets.append(LoggedSet(orderIndex: 9, isCompleted: true))
            }),
            ("add a set by its parent link", { session, context in
                let set = LoggedSet(orderIndex: 9, isCompleted: true)
                context.insert(set)
                set.loggedExercise = session.sortedLoggedExercises[0]
            }),
            ("remove a set row", { session, context in context.delete(session.sortedLoggedExercises[0].sets[0]) }),
            ("remove an exercise row", { session, context in context.delete(session.sortedLoggedExercises[0]) }),
            ("relink an exercise", { session, _ in
                session.sortedLoggedExercises[0].exercise = session.sortedLoggedExercises[1].exercise
            }),
            ("edit a library exercise", { session, _ in
                try XCTUnwrap(session.sortedLoggedExercises[0].exercise).equipmentRaw = "cable"
            }),
            ("log a new workout", { session, context in
                context.insert(self.makeSession(exercise: session.sortedLoggedExercises[0].exercise))
            }),
        ]
        for (name, edit) in edits {
            try resetStore()
            let context = try openStore()
            let bench = makeExercise("Bench Press"), row = makeExercise("Row")
            let session = makeSession(exercise: bench)
            session.loggedExercises.append(makeLoggedExercise(orderIndex: 1, exercise: row))
            context.insert(session)
            try context.save()
            try edit(session, context)

            let sessions = try fetchSessions(in: context)
            XCTAssertNil(ExerciseHistoryStoreReader.entries(for: sessions), name)

            try context.save()
            XCTAssertEqual(
                ExerciseHistoryStoreReader.entries(for: sessions),
                ExerciseHistorySummary.walkedEntries(from: sessions),
                name
            )
        }
    }

    func testUnsavedActiveWorkoutEditsDoNotForceTheWalkUntilTheWorkoutFinishes() throws {
        let context = try openStore()
        let bench = makeExercise("Bench Press")
        let completed = makeSession(exercise: bench)
        let active = makeSession(exercise: bench, status: .active)
        context.insert(completed)
        context.insert(active)
        try context.save()

        active.sortedLoggedExercises[0].sets[0].reps = 12
        XCTAssertEqual(ExerciseHistoryStoreReader.entries(for: [completed])?.count, 1)

        active.status = .completed
        XCTAssertNil(ExerciseHistoryStoreReader.entries(for: [completed, active]))
        try context.save()
        XCTAssertEqual(ExerciseHistoryStoreReader.entries(for: [completed, active])?.count, 2)
    }

    func testReadsWhatAnotherContextSaved() throws {
        let context = try openStore()
        let session = makeSession(exercise: makeExercise("Bench Press"))
        context.insert(session)
        try context.save()

        let other = ModelContext(context.container)
        let otherSets = try other.fetch(FetchDescriptor<LoggedSet>())
        otherSets.forEach { $0.isCompleted = false }
        XCTAssertEqual(ExerciseHistoryStoreReader.entries(for: [session])?.count, 1, "Not saved yet")
        try other.save()
        XCTAssertEqual(ExerciseHistoryStoreReader.entries(for: [session]), [])

        otherSets.forEach { $0.isCompleted = true }
        try other.save()
        XCTAssertEqual(ExerciseHistoryStoreReader.entries(for: [session])?.count, 1)

        try LocalDataResetService().reset(context: ModelContext(context.container))
        XCTAssertEqual(try ExerciseHistoryStoreReader.entries(for: [makeSession(exercise: nil)], storeURL: storeURL), [])
    }

    func testReadingNeverChangesTheStore() throws {
        try seedMessyHistory()
        let context = try openStore()
        let sessions = try fetchSessions(in: context)
        let before = try storeContents()

        for _ in 0..<5 {
            XCTAssertNotNil(ExerciseHistoryStoreReader.entries(for: sessions))
        }

        XCTAssertEqual(try storeContents(), before)
    }

    func testRefusesAStoreItCannotRead() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let session = makeSession(exercise: makeExercise("Bench Press"))
        XCTAssertNil(ExerciseHistoryStoreReader.entries(for: [session]), "Not in a store")
        container.mainContext.insert(session)
        try container.mainContext.save()
        XCTAssertNil(ExerciseHistoryStoreReader.entries(for: [session]))

        XCTAssertThrowsError(try ExerciseHistoryStoreReader.entries(for: [session], storeURL: storeURL))
        XCTAssertEqual(try storeContents(), [:], "A missing store is not created")

        try Data("not a database".utf8).write(to: storeURL)
        XCTAssertThrowsError(try ExerciseHistoryStoreReader.entries(for: [session], storeURL: storeURL))
        try resetStore()

        try makeStoreFromAnotherBuild()
        let before = try storeContents()["Baros.store"]
        XCTAssertThrowsError(try ExerciseHistoryStoreReader.entries(for: [session], storeURL: storeURL))
        XCTAssertEqual(try storeContents()["Baros.store"], before, "A store from another build is not migrated")
    }

    // MARK: - Fixtures

    /// Every kind of session holds every kind of logged exercise, each with a different number of
    /// completed sets among incomplete and tombstoned ones.
    private func seedMessyHistory() throws {
        let context = try openStore()
        let legacy = makeExercise("Legacy Row")
        legacy.primaryMuscleGroupRaw = "other"
        legacy.primaryMuscleRaw = "Quadriceps"
        let unknownMuscle = makeExercise("Unknown Muscle")
        unknownMuscle.primaryMuscleGroupRaw = "retired_group"
        unknownMuscle.primaryMuscleRaw = "Chest"
        let archived = makeExercise("Archived Press")
        archived.isArchived = true
        let deleted = makeExercise("Deleted Curl")
        deleted.deletedAt = .now
        let otherOwners = makeExercise("Bench Press")
        otherOwners.syncOwnerTokenIdentifier = "issuer|someone_else"
        let library = [makeExercise("Bench Press"), legacy, unknownMuscle, archived, deleted, otherOwners]
        library.forEach(context.insert)

        let sameDay = Date(timeIntervalSince1970: 1_700_000_000)
        let kinds: [(Date, WorkoutSessionStatus, String?, Date?)] = [
            (sameDay, .completed, owner, nil),
            (sameDay, .completed, owner, nil),
            (sameDay.addingTimeInterval(-86_400), .completed, nil, nil),
            (sameDay.addingTimeInterval(86_400), .completed, "issuer|someone_else", nil),
            (sameDay.addingTimeInterval(86_400), .completed, owner, sameDay),
            (sameDay.addingTimeInterval(86_400), .active, owner, nil),
            (sameDay.addingTimeInterval(86_400), .discarded, owner, nil),
        ]
        for (index, (startedAt, status, sessionOwner, deletedAt)) in kinds.enumerated() {
            let session = WorkoutSession(
                title: "Workout \(index)", startedAt: startedAt, status: status, source: .blank,
                deletedAt: deletedAt, syncOwnerTokenIdentifier: sessionOwner
            )
            context.insert(session)
            var logged = library.map { LoggedExercise(orderIndex: 0, exercise: $0) }
            for exercise in library + [nil] {
                let row = LoggedExercise(orderIndex: 0, exercise: exercise, exerciseSnapshotName: exercise?.name ?? "Gone")
                row.exerciseSnapshotEquipmentRaw = "other"
                row.exerciseSnapshotPrimaryMuscleGroupRaw = "other"
                row.hasSnapshotMetadata = false
                logged.append(row)
            }
            logged.append(LoggedExercise(
                orderIndex: 0, exercise: library[0], exerciseSnapshotName: "Old Name \(index)",
                exerciseSnapshotEquipmentRaw: "dumbbell"
            ))
            logged.append(LoggedExercise(
                orderIndex: 0, exerciseSnapshotName: "bench press", exerciseSnapshotEquipmentRaw: "barbell"
            ))
            logged.append(LoggedExercise(orderIndex: 0, exercise: library[0], deletedAt: .now))
            for (position, row) in logged.enumerated() {
                // Not the order the rows were created in.
                row.orderIndex = (position * 7 + index) % logged.count
                row.session = session
                for set in 0..<(position % 4 + 3) {
                    row.sets.append(LoggedSet(
                        orderIndex: set, isCompleted: set > 0 && position != 3, deletedAt: set == 1 ? .now : nil
                    ))
                }
            }
        }
        try context.save()
    }

    private func makeExercise(_ name: String) -> Exercise {
        Exercise(
            name: name, category: .strength, equipment: .barbell, primaryMuscleGroup: .chest,
            syncOwnerTokenIdentifier: owner
        )
    }

    private func makeLoggedExercise(orderIndex: Int = 0, exercise: Exercise?) -> LoggedExercise {
        LoggedExercise(
            orderIndex: orderIndex, exercise: exercise,
            sets: [LoggedSet(orderIndex: 0, isCompleted: true), LoggedSet(orderIndex: 1, isCompleted: true)]
        )
    }

    private func makeSession(exercise: Exercise?, status: WorkoutSessionStatus = .completed) -> WorkoutSession {
        WorkoutSession(
            title: "Push", startedAt: Date(timeIntervalSince1970: 100), status: status, source: .blank,
            syncOwnerTokenIdentifier: owner, loggedExercises: [makeLoggedExercise(exercise: exercise)]
        )
    }

    private func openStore() throws -> ModelContext {
        let context = ModelContext(try SwiftDataTestSupport.makeDiskBackedContainer(storeURL: storeURL))
        context.autosaveEnabled = false
        return context
    }

    private func fetchSessions(in context: ModelContext) throws -> [WorkoutSession] {
        try context.fetch(FetchDescriptor<WorkoutSession>(sortBy: [
            SortDescriptor(\.startedAt, order: .reverse), SortDescriptor(\.title),
        ]))
    }

    /// Core Data rather than a `ModelContainer`, which closes its store some time after it's released
    /// and can still be writing the file when the test reads it.
    private func makeStoreFromAnotherBuild() throws {
        let model = try XCTUnwrap(NSManagedObjectModel.makeManagedObjectModel(for: [UserSettings.self]))
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: storeURL,
            options: [NSPersistentHistoryTrackingKey: true]
        )
        try coordinator.remove(store)
    }

    private func resetStore() throws {
        for name in try storeContents().keys {
            try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// The database and its write-ahead log. The `-shm` file is only an index of the log, and
    /// SQLite marks who is reading in it.
    private func storeContents() throws -> [String: Data] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter {
            $0.hasSuffix(".store") || $0.hasSuffix("-wal") || $0.hasSuffix("-shm")
        }
        return try Dictionary(uniqueKeysWithValues: names.map { name in
            (name, name.hasSuffix("-shm") ? Data() : try Data(contentsOf: directory.appendingPathComponent(name)))
        })
    }
}
