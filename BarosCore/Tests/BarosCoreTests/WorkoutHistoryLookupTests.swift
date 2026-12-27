import SwiftData
import XCTest
@testable import BarosCore

/// The predicate lookups must answer as a walk over every stored row does.
@MainActor
final class WorkoutHistoryLookupTests: XCTestCase {
    private let owner = "owner"
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private var context: ModelContext!
    private var storeURL: URL!

    // On disk, because an unsaved change and the saved row can then disagree.
    override func setUp() async throws {
        storeURL = FileManager.default.temporaryDirectory.appendingPathComponent("lookups-\(UUID().uuidString).store")
        context = ModelContext(try SwiftDataTestSupport.makeDiskBackedContainer(storeURL: storeURL))
        context.autosaveEnabled = false
    }

    override func tearDown() async throws {
        context = nil
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: storeURL.path + suffix)
        }
    }

    // MARK: - Archive or delete

    func testRemovalArchivesForAnyLinkedRow() throws {
        let tombstoned = insertExercise("Tombstoned")
        insertWorkout([tombstoned]).loggedExercises[0].markDeleted()
        let deletedWorkout = insertExercise("Deleted workout")
        insertWorkout([deletedWorkout]).markDeletedCascade()
        let otherOwner = insertExercise("Other owner")
        insertWorkout([otherOwner], owner: "someone else")
        let active = insertExercise("Active workout")
        insertWorkout([active], status: .active)
        let withoutSession = insertExercise("No session")
        context.insert(LoggedExercise(orderIndex: 0, exercise: withoutSession))
        let legacy = insertExercise("Legacy")
        let legacyRow = insertWorkout([legacy]).loggedExercises[0]
        legacyRow.hasSnapshotMetadata = false
        legacyRow.trackingMethodRaw = nil
        legacyRow.exerciseSnapshotName = "Old name"
        let exercises = [tombstoned, deletedWorkout, otherOwner, active, withoutSession, legacy]

        for exercise in exercises {
            try assertRemoval(of: exercise, is: .archived, "\(exercise.name), unsaved")
        }
        try context.save()
        for exercise in exercises {
            try assertRemoval(of: exercise, is: .archived, "\(exercise.name), saved")
        }
    }

    func testRemovalDeletesWhenOnlyUnlinkedOrOtherRowsExist() throws {
        let curl = insertExercise("Curl")
        insertWorkout([insertExercise("Squat")])
        // A legacy row with the same name but no link has never counted.
        insertUnlinkedRow(named: "Curl")
        try assertRemoval(of: curl, is: .deleted, "unsaved")
        try context.save()
        try assertRemoval(of: curl, is: .deleted, "saved")
    }

    func testRemovalStillArchivesWhenOneOfTwoSavedRowsHasAnUnsavedUnlinkRelinkOrDelete() throws {
        let curl = insertExercise("Curl")
        let squat = insertExercise("Squat")
        insertWorkout([curl])
        insertWorkout([curl])
        try context.save()

        let changes: [(String, (LoggedExercise) -> Void)] = [
            ("unlinked", { $0.exercise = nil }),
            ("relinked", { $0.exercise = squat }),
            ("deleted", { [context] row in
                // iOS 26 crashes when it rolls back a cascade to sets that were never loaded.
                _ = row.sets.map(\.orderIndex)
                context!.delete(row)
            }),
        ]
        for (name, change) in changes {
            // Each row in turn, because SQLite may return either one first.
            for index in 0..<2 {
                let rows = try context.fetch(FetchDescriptor<LoggedExercise>(sortBy: [SortDescriptor(\.id)]))
                change(rows[index])
                try assertRemoval(of: curl, is: .archived, "row \(index) \(name)")
                context.rollback()
            }
            for row in try context.fetch(FetchDescriptor<LoggedExercise>()) { change(row) }
            try assertRemoval(of: curl, is: .deleted, "both rows \(name)")
            context.rollback()
        }
    }

    // MARK: - Starting sets for an added exercise

    func testAddedExerciseIgnoresUnlinkedLegacyRowsWithItsName() throws {
        let curl = insertExercise("Curl")
        insertUnlinkedRow(named: "Curl")
        let edited = insertWorkout([insertExercise("Bench")], day: 10)
        try context.save()
        XCTAssertEqual(try assertSameStartingKinds(adding: [curl], to: edited), [[.working]])
    }

    func testAddedExerciseUsesUnsavedHistory() throws {
        let curl = insertExercise("Curl")
        let squat = insertExercise("Squat")
        let linkedLater = insertWorkout([squat], kinds: [.warmup, .failure], day: 1)
        let edited = insertWorkout([insertExercise("Bench")], day: 10)
        try context.save()
        XCTAssertEqual(try assertSameStartingKinds(adding: [curl], to: edited), [[.working]])

        linkedLater.loggedExercises[0].exercise = curl
        XCTAssertEqual(try assertSameStartingKinds(adding: [curl], to: edited), [[.warmup, .failure]])

        insertWorkout([curl], kinds: [.drop], day: 2)
        XCTAssertEqual(try assertSameStartingKinds(adding: [curl, squat], to: edited), [[.drop], [.working]])
    }

    func testAddedExercisesStartAsAFullHistoryWalkWouldAcrossMessyStores() throws {
        var random = SeededGenerator(state: 7)
        let library = (0..<6).map { insertExercise("Exercise \($0)") }
        let never = insertExercise("Never")
        var sessions: [WorkoutSession] = []
        for _ in 0..<60 {
            let session = insertWorkout(
                (0..<3).map { _ in library.randomElement(using: &random)! },
                kinds: (0..<3).map { _ in SetKind.allCases.randomElement(using: &random)! },
                // Few days, so some workouts share a start time.
                day: Double(Int.random(in: 0..<25, using: &random)),
                owner: [owner, owner, nil, "someone else"].randomElement(using: &random)!,
                status: [.completed, .completed, .completed, .active, .discarded].randomElement(using: &random)!
            )
            for row in session.loggedExercises {
                switch Int.random(in: 0..<8, using: &random) {
                case 0: row.markDeleted()
                case 1: row.exercise = nil
                case 2: row.exerciseSnapshotName = "Renamed"
                case 3: row.sets.forEach { $0.isCompleted = false }
                case 4: row.sets[0].markDeleted()
                default: break
                }
            }
            if Int.random(in: 0..<10, using: &random) == 0 { session.markDeletedCascade() }
            sessions.append(session)
        }
        try context.save()

        var foundHistory = 0
        for session in sessions where session.status == .completed {
            for viewer in [owner, nil] {
                let kinds = try assertSameStartingKinds(adding: library + [never], to: session, viewer: viewer)
                foundHistory += kinds.filter { $0 != [.working] }.count
            }
        }
        XCTAssertGreaterThan(foundHistory, 100)
    }

    // MARK: - One completed workout

    func testCompletedDescriptorFindsOnlyThatCompletedWorkout() throws {
        let bench = insertExercise("Bench")
        let wanted = insertWorkout([bench])
        insertWorkout([bench])
        let active = insertWorkout([bench], status: .active)
        try context.save()

        XCTAssertEqual(try context.fetch(WorkoutSession.completed(id: wanted.id)).map(\.id), [wanted.id])
        XCTAssertTrue(try context.fetch(WorkoutSession.completed(id: active.id)).isEmpty)
        XCTAssertTrue(try context.fetch(WorkoutSession.completed(id: UUID())).isEmpty)
        // The view tells a deleted or other owner's workout apart afterwards.
        wanted.markDeletedCascade()
        let found = try context.fetch(WorkoutSession.completed(id: wanted.id))
        XCTAssertTrue(WorkoutSession.visibleCompletedSessions(from: found, ownerTokenIdentifier: owner).isEmpty)
    }

    // MARK: - Helpers

    private func assertRemoval(
        of exercise: Exercise, is expected: ExerciseRemovalOutcome, _ message: String,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let hasLinkedRow = try context.fetch(FetchDescriptor<LoggedExercise>()).contains { $0.exercise?.id == exercise.id }
        XCTAssertEqual(hasLinkedRow ? .archived : .deleted, expected, "walk: \(message)", file: file, line: line)
        XCTAssertEqual(try exercise.removalOutcome(context: context), expected, message, file: file, line: line)
    }

    /// Adds with the narrowed history and with every session, and returns the added sets' kinds.
    @discardableResult
    private func assertSameStartingKinds(
        adding exercises: [Exercise], to session: WorkoutSession, viewer: String? = "owner",
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> [[SetKind]] {
        func added(_ history: [WorkoutSession]) -> [[SetKind]] {
            var draft = CompletedWorkoutEditDraft(session: session)
            draft.exercises = []
            draft.appendExercises(exercises, history: history, ownerTokenIdentifier: viewer)
            return draft.exercises.map { $0.sets.map(\.kind) }
        }
        let everySession = try context.fetch(FetchDescriptor<WorkoutSession>())
        let narrowed = added(try WorkoutSession.sessions(logging: exercises, context: context))
        XCTAssertEqual(narrowed, added(everySession), file: file, line: line)
        return narrowed
    }

    private func insertExercise(_ name: String) -> Exercise {
        let exercise = Exercise(
            name: name, category: .strength, equipment: .barbell, primaryMuscleGroup: .chest,
            syncOwnerTokenIdentifier: owner
        )
        context.insert(exercise)
        return exercise
    }

    @discardableResult
    private func insertWorkout(
        _ exercises: [Exercise?], kinds: [SetKind] = [.working], day: Double = 0,
        owner: String? = "owner", status: WorkoutSessionStatus = .completed
    ) -> WorkoutSession {
        let startedAt = start.addingTimeInterval(day * 86_400)
        let session = WorkoutSession(
            title: "Workout", startedAt: startedAt, endedAt: startedAt.addingTimeInterval(600), durationSeconds: 600,
            status: status, source: .blank, syncOwnerTokenIdentifier: owner
        )
        context.insert(session)
        for (index, exercise) in exercises.enumerated() {
            let row = LoggedExercise(orderIndex: index, exercise: exercise)
            context.insert(row)
            row.session = session
            for (setIndex, kind) in kinds.enumerated() {
                let set = LoggedSet(orderIndex: setIndex, weight: 100, reps: 5, kind: kind, isCompleted: true)
                context.insert(set)
                set.loggedExercise = row
            }
        }
        return session
    }

    private func insertUnlinkedRow(named name: String) {
        let row = insertWorkout([nil], kinds: [.warmup, .drop]).loggedExercises[0]
        row.exerciseSnapshotName = name
        row.exerciseSnapshotEquipmentRaw = ExerciseEquipment.barbell.rawValue
        row.hasSnapshotMetadata = false
    }

    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 32)
        }
    }
}
