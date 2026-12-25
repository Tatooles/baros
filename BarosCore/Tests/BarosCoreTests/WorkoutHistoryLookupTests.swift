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
            ("deleted", { [context] in context!.delete($0) }),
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

    // MARK: - Helpers

    private func assertRemoval(
        of exercise: Exercise, is expected: ExerciseRemovalOutcome, _ message: String,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let hasLinkedRow = try context.fetch(FetchDescriptor<LoggedExercise>()).contains { $0.exercise?.id == exercise.id }
        XCTAssertEqual(hasLinkedRow ? .archived : .deleted, expected, "walk: \(message)", file: file, line: line)
        XCTAssertEqual(try exercise.removalOutcome(context: context), expected, message, file: file, line: line)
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
}
