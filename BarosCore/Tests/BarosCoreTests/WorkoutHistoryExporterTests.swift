import SwiftData
import XCTest
@testable import BarosCore

@MainActor
final class WorkoutHistoryExporterTests: XCTestCase {
    private let ownerA = "issuer|owner_a"
    private let ownerB = "issuer|owner_b"
    private var container: ModelContainer!
    private var directory: URL!

    override func setUp() async throws {
        container = try SwiftDataTestSupport.makeInMemoryContainer()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        container = nil
    }

    func testFileHoldsOnlyTheOwnersCompletedWorkoutsByteForByte() async throws {
        let context = container.mainContext
        insertTrickyWorkouts(in: context)
        for (index, owner) in [ownerB, ownerA, ownerA].enumerated() {
            let hidden = insertWorkout(id: 90 + index, title: "Hidden", owner: owner, in: context)
            if index == 1 { hidden.statusRaw = WorkoutSessionStatus.active.rawValue }
            if index == 2 { hidden.deletedAt = Date(timeIntervalSince1970: 1) }
        }
        try context.save()

        let contents = try await exportedText(from: context, unit: .kilograms)

        XCTAssertEqual(Data(contents.utf8), Data(trickyWorkoutsFile.utf8), contents)
    }

    func testFileIncludesUnsavedEditsWithoutSavingThem() async throws {
        let context = container.mainContext
        context.autosaveEnabled = false
        let edited = insertWorkout(id: 1, title: "Saved title", owner: ownerA, in: context)
        let deleted = insertWorkout(id: 2, title: "Deleted", owner: ownerA, in: context)
        try context.save()
        edited.title = "Unsaved title"
        context.delete(deleted)
        insertWorkout(id: 3, title: "Unsaved workout", owner: ownerA, in: context)

        let contents = try await exportedText(from: context)

        XCTAssertTrue(contents.contains("Unsaved title"))
        XCTAssertTrue(contents.contains("Unsaved workout"))
        XCTAssertFalse(contents.contains("Saved title"))
        XCTAssertFalse(contents.contains("Deleted"))
        XCTAssertTrue(context.hasChanges)
    }

    func testOwnerChangeDuringExportDeletesTheFile() async throws {
        let context = container.mainContext
        insertWorkout(id: 1, title: "Push", owner: ownerA, in: context)
        try context.save()
        var owners = [ownerA, ownerB]

        do {
            _ = try await WorkoutHistoryExporter.shared.export(
                from: context, unit: .pounds, directory: directory, currentOwner: { owners.removeFirst() }
            )
            XCTFail("Expected the export to be discarded")
        } catch is CancellationError {}
        XCTAssertTrue(owners.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testCancelledExportLeavesNoFile() async throws {
        let context = container.mainContext
        insertWorkout(id: 1, title: "Push", owner: ownerA, in: context)
        try context.save()

        let task = Task { try await exportedText(from: context) }
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected the export to stop")
        } catch is CancellationError {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testExportCancelledAfterWritingKeepsOnlyTheEarlierFile() async throws {
        let context = container.mainContext
        let workout = insertWorkout(id: 1, title: "First export", owner: ownerA, in: context)
        try context.save()
        let earlier = try await exportedText(from: context)
        let earlierFiles = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        workout.title = "Second export"
        try context.save()

        // The exporter asks for the owner again once the file is written.
        var ownerChecks = 0
        let task = Task {
            try await WorkoutHistoryExporter.shared.export(
                from: context, unit: .pounds, directory: directory,
                currentOwner: {
                    ownerChecks += 1
                    if ownerChecks == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                    return self.ownerA
                }
            )
        }

        do {
            _ = try await task.value
            XCTFail("Expected the export to stop")
        } catch is CancellationError {}
        XCTAssertEqual(ownerChecks, 2)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(files, earlierFiles)
        let file = directory.appendingPathComponent(try XCTUnwrap(files.first))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), earlier)
    }

    func testNoCompletedWorkoutsReturnsNoFile() async throws {
        let context = container.mainContext
        insertWorkout(id: 1, title: "Someone else's", owner: ownerB, in: context)
        try context.save()

        let url = try await WorkoutHistoryExporter.shared.export(
            from: context, unit: .pounds, directory: directory, currentOwner: { self.ownerA }
        )

        XCTAssertNil(url)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testWriteFailureIsThrown() async throws {
        let context = container.mainContext
        insertWorkout(id: 1, title: "Push", owner: ownerA, in: context)
        try context.save()
        try FileManager.default.removeItem(at: directory)

        do {
            _ = try await exportedText(from: context)
            XCTFail("Expected the write to fail")
        } catch {
            XCTAssertFalse(error is CancellationError)
        }
    }

    private func exportedText(from context: ModelContext, unit: MeasurementUnit = .pounds) async throws -> String {
        let url = try await WorkoutHistoryExporter.shared.export(
            from: context, unit: unit, directory: directory, currentOwner: { self.ownerA }
        )
        return try String(decoding: Data(contentsOf: XCTUnwrap(url)), as: UTF8.self)
    }

    @discardableResult
    private func insertWorkout(id: Int, title: String, owner: String?, in context: ModelContext) -> WorkoutSession {
        let session = WorkoutSession(
            id: uuid(id), title: title, startedAt: Date(timeIntervalSince1970: 0), status: .completed,
            source: .blank, syncOwnerTokenIdentifier: owner
        )
        context.insert(session)
        let exercise = LoggedExercise(id: uuid(id * 100), orderIndex: 0, exerciseSnapshotName: "Squat")
        context.insert(exercise)
        exercise.session = session
        let set = LoggedSet(id: uuid(id * 10_000), orderIndex: 0, weight: 225, reps: 3)
        context.insert(set)
        set.loggedExercise = exercise
        return session
    }

    /// Inserted out of order. The text needs quoting, guards against formulas, or has characters that
    /// look like the ones that need quoting.
    private func insertTrickyWorkouts(in context: ModelContext) {
        let later = WorkoutSession(
            id: uuid(1), title: "Legs 🦵🏽, \"heavy\"", startedAt: Date(timeIntervalSince1970: 1_700_000_000.9996),
            notes: "one\ntwo\rthree", status: .completed, source: .blank, syncOwnerTokenIdentifier: ownerA
        )
        let earlier = WorkoutSession(
            id: uuid(2), title: "=1+1", startedAt: Date(timeIntervalSince1970: 0.4), notes: "≠ café",
            status: .completed, source: .blank
        )
        let empty = WorkoutSession(
            id: uuid(3), title: "No exercises", startedAt: Date(timeIntervalSince1970: 5), status: .completed,
            source: .blank, syncOwnerTokenIdentifier: ownerA
        )
        let group = uuid(500)
        let exercises = [
            LoggedExercise(id: uuid(12), orderIndex: 1, exerciseSnapshotName: "Curl", notes: "\t-slow", supersetGroupID: group),
            LoggedExercise(id: uuid(11), orderIndex: 0, exerciseSnapshotName: "Squat", supersetGroupID: group),
            LoggedExercise(id: uuid(13), orderIndex: 2, exerciseSnapshotName: "Plank", notes: "💪,"),
            LoggedExercise(id: uuid(14), orderIndex: 3, exerciseSnapshotName: "Gone", deletedAt: .now)
        ]
        let sets = [
            (exercises[1], LoggedSet(id: uuid(22), orderIndex: 1, weight: 225, reps: 3, rpe: 8.5, isCompleted: true,
                                     completedAt: Date(timeIntervalSince1970: 1_700_000_100), notes: "\u{200B}@x")),
            (exercises[1], LoggedSet(id: uuid(21), orderIndex: 0, weight: 0, kind: .warmup)),
            (exercises[1], LoggedSet(id: uuid(23), orderIndex: 2, weight: 1, reps: 1, deletedAt: .now)),
            (exercises[0], LoggedSet(id: uuid(24), orderIndex: 0, weight: 42.1259, reps: 12, kind: .drop)),
            (exercises[2], LoggedSet(id: uuid(25), orderIndex: 0, durationSeconds: 90)),
            (exercises[3], LoggedSet(id: uuid(26), orderIndex: 0, weight: 1, reps: 1))
        ]
        for session in [later, empty, earlier] { context.insert(session) }
        for exercise in exercises {
            context.insert(exercise)
            exercise.session = later
        }
        for (exercise, set) in sets {
            context.insert(set)
            set.loggedExercise = exercise
        }
        let exercise = LoggedExercise(id: uuid(15), orderIndex: 0, exerciseSnapshotName: "Row")
        context.insert(exercise)
        exercise.session = earlier
        let set = LoggedSet(id: uuid(27), orderIndex: 0, reps: 8)
        context.insert(set)
        set.loggedExercise = exercise
    }

    /// Written by the exporter that walked relationships on the main actor, before this one replaced it.
    private let trickyWorkoutsFile = [
        "workout_date,workout_title,workout_notes,exercise_order,exercise_name,exercise_notes,set_order,set_kind,is_completed,weight,reps,unit,rpe,set_notes,completed_at,workout_id,logged_exercise_id,set_id,superset,duration_seconds",
        "1970-01-01T00:00:00Z,'=1+1,≠ café,1,Row,,1,working,false,,8,kilograms,,,,00000000-0000-0000-0000-000000000002,00000000-0000-0000-0000-000000000015,00000000-0000-0000-0000-000000000027,,",
        "2023-11-14T22:13:21Z,\"Legs 🦵🏽, \"\"heavy\"\"\",\"one",
        "two\rthree\",1,Squat,,1,warmup,false,0,,kilograms,,,,00000000-0000-0000-0000-000000000001,00000000-0000-0000-0000-000000000011,00000000-0000-0000-0000-000000000021,1,",
        "2023-11-14T22:13:21Z,\"Legs 🦵🏽, \"\"heavy\"\"\",\"one",
        "two\rthree\",1,Squat,,2,working,true,102.058,3,kilograms,8.5,'\u{200B}@x,2023-11-14T22:15:00Z,00000000-0000-0000-0000-000000000001,00000000-0000-0000-0000-000000000011,00000000-0000-0000-0000-000000000022,1,",
        "2023-11-14T22:13:21Z,\"Legs 🦵🏽, \"\"heavy\"\"\",\"one",
        "two\rthree\",2,Curl,'\t-slow,1,drop,false,19.108,12,kilograms,,,,00000000-0000-0000-0000-000000000001,00000000-0000-0000-0000-000000000012,00000000-0000-0000-0000-000000000024,1,",
        "2023-11-14T22:13:21Z,\"Legs 🦵🏽, \"\"heavy\"\"\",\"one",
        "two\rthree\",3,Plank,\"💪,\",1,working,false,,,kilograms,,,,00000000-0000-0000-0000-000000000001,00000000-0000-0000-0000-000000000013,00000000-0000-0000-0000-000000000025,,90",
        ""
    ].joined(separator: "\n")

    private func uuid(_ value: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", value))!
    }
}
