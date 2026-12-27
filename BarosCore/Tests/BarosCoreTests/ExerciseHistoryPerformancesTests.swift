import SwiftData
import XCTest
@testable import BarosCore

/// The scoped fetch must return what walking every workout returns.
@MainActor
final class ExerciseHistoryPerformancesTests: XCTestCase {
    private let owner = "issuer|history_owner"
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }

    override func setUp() async throws {
        container = try SwiftDataTestSupport.makeInMemoryContainer()
    }

    override func tearDown() async throws {
        container = nil
    }

    func testMatchesTheFullWalkForLinkedRenamedMergedLegacyDeletedAndForeignRows() throws {
        let bench = insertExercise("Bench Press")
        let squat = insertExercise("Squat")
        let archived = insertExercise("Old Curl")
        archived.isArchived = true
        insertWorkout("Linked", day: 1, [row(bench, weight: 185), row(squat, weight: 225)])
        insertWorkout("Twice", day: 2, [row(squat), row(bench, weight: 190), row(bench, weight: 200)])
        insertWorkout("Renamed", day: 3, [row(bench, named: "Flat Bench", weight: 205)])
        insertWorkout("Merged", day: 4, [row(bench, named: "Dumbbell Press", equipment: .dumbbell, weight: 80)])
        insertWorkout("Legacy", day: 5, [row(nil, named: "BENCH press", weight: 210), row(archived)])
        insertWorkout("Legacy other equipment", day: 6, [row(nil, named: "Bench Press", equipment: .machine, weight: 300)])
        insertWorkout("Legacy unknown equipment", day: 7, [row(nil, named: "Bench Press", hasMetadata: false, weight: 310)])
        insertWorkout("Legacy alone", day: 8, [row(nil, named: "Landmine Press", weight: 90)])
        insertWorkout("Ownerless", day: 9, owner: nil, [row(bench, weight: 195)])
        insertWorkout("Someone else's", day: 10, owner: "issuer|other", [row(bench, weight: 400)])
        insertWorkout("Unfinished", day: 11, status: .active, [row(bench, weight: 410)])
        insertWorkout("Nothing completed", day: 12, [row(bench, weight: 420, isCompleted: false)])
        insertWorkout("Deleted workout", day: 13, [row(bench, weight: 430)]).deletedAt = .now
        insertWorkout("Deleted row", day: 14, [row(bench, weight: 440), row(squat)])
            .loggedExercises.first { $0.exercise === bench }?.deletedAt = .now
        insertWorkout("Deleted set", day: 15, [row(bench, weight: 450)]).loggedExercises[0].sets[0].deletedAt = .now
        try context.save()

        try assertMatchesFullWalk()

        let history = try XCTUnwrap(fetch(ExerciseHistoryRoute(exerciseID: bench.id, name: bench.name)))
        XCTAssertEqual(
            history.performances.groups.map(\.title),
            ["Ownerless", "Legacy", "Merged", "Renamed", "Twice", "Linked"]
        )
        XCTAssertEqual(history.performances.groups[4].setEntries.map(\.set.weight), [190, 200])
    }

    func testMatchesTheFullWalkWhenEveryRowIsLinked() throws {
        let bench = insertExercise("Bench Press")
        let duplicate = insertExercise("Bench Press")
        insertWorkout("First", day: 1, [row(bench, weight: 185), row(duplicate, weight: 225)])
        insertWorkout("Renamed", day: 2, [row(bench, named: "Flat Bench", equipment: .machine, weight: 205)])
        try context.save()

        try assertMatchesFullWalk()
    }

    /// Workouts that started together list by title, but the index names the exercise after the first
    /// one it reads, whichever title that has.
    func testMatchesTheFullWalkWhenTheNewestWorkoutsStartedTogether() throws {
        for (day, titles) in [["A", "B"], ["B", "A"]].enumerated() {
            let exercise = insertExercise("Press \(day)")
            insertWorkout("Earlier", day: 1, [row(exercise, weight: 100)])
            insertWorkout(titles[0], day: 2 + day, [row(exercise, named: "Barbell Press \(day)", weight: 185)])
            // Saved one at a time, so the store reads both pairs in the same order and one of them
            // disagrees with the titles.
            try context.save()
            insertWorkout(titles[1], day: 2 + day, [
                row(exercise, named: "Machine Press \(day)", equipment: .machine, weight: 300),
            ])
            try context.save()
        }

        try assertMatchesFullWalk()
    }

    /// Two exercises claim the name, so neither may take the unlinked row.
    func testAmbiguousUnlinkedRowStaysOutOfBothExercises() throws {
        let bench = insertExercise("Bench Press")
        let duplicate = insertExercise("Bench Press")
        insertWorkout("First", day: 1, [row(bench, weight: 185)])
        insertWorkout("Second", day: 2, [row(duplicate, weight: 225)])
        insertWorkout("Unlinked", day: 3, [row(nil, named: "Bench Press", weight: 300)])
        try context.save()

        try assertMatchesFullWalk()
        for exercise in [bench, duplicate] {
            let history = try XCTUnwrap(fetch(ExerciseHistoryRoute(exerciseID: exercise.id, name: exercise.name)))
            XCTAssertEqual(history.performances.groups.count, 1)
        }
    }

    /// An exercise with no linked rows still owns unlinked rows that carry its library name.
    func testUnlinkedRowsJoinAnExerciseByItsLibraryName() throws {
        let bench = insertExercise("Bench Press")
        insertWorkout("Unlinked", day: 1, [row(nil, named: "bench press", weight: 185)])
        try context.save()

        let history = try XCTUnwrap(fetch(ExerciseHistoryRoute(exerciseID: bench.id, name: bench.name)))
        XCTAssertEqual(history.performances.groups.map(\.title), ["Unlinked"])
        try assertMatchesFullWalk()
    }

    func testExerciseWithoutCompletedSetsHasNoHistory() throws {
        let bench = insertExercise("Bench Press")
        insertWorkout("Now", day: 1, status: .active, [row(bench, weight: 185)])
        try context.save()

        XCTAssertNil(try fetch(ExerciseHistoryRoute(exerciseID: bench.id, name: bench.name)))
    }

    func testFetchSeesUnsavedChanges() throws {
        let bench = insertExercise("Bench Press")
        let workout = insertWorkout("Saved", day: 1, [row(bench, weight: 185)])
        try context.save()
        context.autosaveEnabled = false

        workout.loggedExercises[0].sets[0].weight = 200
        insertWorkout("Unsaved", day: 2, [row(bench, weight: 190)])

        let history = try XCTUnwrap(fetch(ExerciseHistoryRoute(exerciseID: bench.id, name: bench.name)))
        XCTAssertEqual(history.performances.groups.map(\.title), ["Unsaved", "Saved"])
        XCTAssertEqual(history.performances.records?.heaviestRep?.weight, 200)
    }

    func testCacheLoadsAnExerciseOnceAndANewCacheSeesLaterWorkouts() throws {
        let bench = insertExercise("Bench Press")
        insertWorkout("First", day: 1, [row(bench, weight: 185)])
        try context.save()
        let summary = try XCTUnwrap(fetch(ExerciseHistoryRoute(exerciseID: bench.id, name: bench.name))).summary
        func titles(in cache: ExerciseHistoryPerformancesCache) -> [String] {
            cache.performances(for: summary, in: context).groups.map(\.title)
        }
        let cache = ExerciseHistoryPerformancesCache(sessions: [], ownerTokenIdentifier: owner)
        XCTAssertEqual(titles(in: cache), ["First"])

        insertWorkout("Second", day: 2, [row(bench, weight: 190)])
        try context.save()
        XCTAssertEqual(titles(in: cache), ["First"], "A re-render reads nothing")
        XCTAssertEqual(
            titles(in: ExerciseHistoryPerformancesCache(sessions: [], ownerTokenIdentifier: owner)),
            ["Second", "First"]
        )
    }

    // MARK: - Comparison with the full walk

    private func assertMatchesFullWalk(file: StaticString = #filePath, line: UInt = #line) throws {
        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>(
            sortBy: [SortDescriptor(\.startedAt, order: .reverse)]
        ))
        let exercises = try context.fetch(FetchDescriptor<Exercise>())
        for ownerTokenIdentifier in [owner, nil, "issuer|other"] {
            let resolved = ExerciseHistorySummary.makeResolvedHistory(
                from: sessions,
                exercises: exercises,
                ownerTokenIdentifier: ownerTokenIdentifier
            )
            func walk(_ summary: ExerciseHistorySummary) -> ExerciseHistoryPerformances {
                ExerciseHistoryPerformances(
                    groups: ExerciseHistorySessionGroup.makeGroups(
                        from: sessions,
                        matching: summary,
                        ownerTokenIdentifier: ownerTokenIdentifier
                    ),
                    equipmentRaw: summary.equipmentRaw
                )
            }

            for summary in resolved.summaries {
                let fetched = try ExerciseHistoryPerformances.fetch(
                    matching: summary,
                    ownerTokenIdentifier: ownerTokenIdentifier,
                    in: context
                )
                XCTAssertEqual(describe(fetched), describe(walk(summary)), summary.name, file: file, line: line)
            }

            let routes = exercises.map { ExerciseHistoryRoute(exerciseID: $0.id, name: $0.name) }
                + sessions.flatMap(\.loggedExercises).map(ExerciseHistoryRoute.init(loggedExercise:))
            for route in routes {
                let expected = resolved.summary(for: route)
                let fetched = try fetch(route, ownerTokenIdentifier: ownerTokenIdentifier)
                XCTAssertEqual(
                    fetched.map { describe($0.summary) + describe($0.performances) },
                    expected.map { describe($0) + describe(walk($0)) },
                    "\(route) for \(ownerTokenIdentifier ?? "signed out")",
                    file: file,
                    line: line
                )
            }
        }
    }

    private func describe(_ summary: ExerciseHistorySummary) -> [String] {
        [
            summary.id,
            summary.name,
            summary.metadataDisplayText ?? "no metadata",
            summary.historyDetailSummaryLabel,
            "\(summary.lastPerformedAt)",
            "\(summary.performanceSessionIDs.map(\.uuidString).sorted())",
        ]
    }

    private func describe(_ performances: ExerciseHistoryPerformances) -> [String] {
        performances.groups.flatMap { group in
            ["workout \(group.id)"] + group.loggedExerciseEntries.map { "\($0.id): \($0.setEntries.map(\.id))" }
        } + [
            "heaviest \(String(describing: performances.records?.heaviestRep?.setID))",
            "estimated \(String(describing: performances.records?.estimated1RM?.setID))",
            "mixed \(String(describing: performances.records?.hasMixedEquipment))",
            "estimates \(performances.records?.estimateHistory.map { "\($0.id) \($0.value)" } ?? [])",
        ]
    }

    private func fetch(
        _ route: ExerciseHistoryRoute
    ) throws -> (summary: ExerciseHistorySummary, performances: ExerciseHistoryPerformances)? {
        try fetch(route, ownerTokenIdentifier: owner)
    }

    private func fetch(
        _ route: ExerciseHistoryRoute,
        ownerTokenIdentifier: String?
    ) throws -> (summary: ExerciseHistorySummary, performances: ExerciseHistoryPerformances)? {
        try ExerciseHistoryPerformances.fetch(for: route, ownerTokenIdentifier: ownerTokenIdentifier, in: context)
    }

    // MARK: - Fixtures

    private func insertExercise(_ name: String) -> Exercise {
        let exercise = Exercise(
            name: name,
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .chest,
            syncOwnerTokenIdentifier: owner
        )
        context.insert(exercise)
        return exercise
    }

    private func row(
        _ exercise: Exercise?,
        named name: String? = nil,
        equipment: ExerciseEquipment = .barbell,
        hasMetadata: Bool = true,
        weight: Double = 100,
        isCompleted: Bool = true
    ) -> LoggedExercise {
        let row = LoggedExercise(
            orderIndex: 0,
            exercise: exercise,
            exerciseSnapshotName: name,
            exerciseSnapshotEquipmentRaw: hasMetadata ? equipment.rawValue : ExerciseEquipment.other.rawValue,
            sets: [LoggedSet(orderIndex: 0, weight: weight, reps: 5, isCompleted: isCompleted)]
        )
        row.hasSnapshotMetadata = hasMetadata
        return row
    }

    @discardableResult
    private func insertWorkout(
        _ title: String,
        day: Int,
        status: WorkoutSessionStatus = .completed,
        owner: String?? = .none,
        _ rows: [LoggedExercise]
    ) -> WorkoutSession {
        for (index, row) in rows.enumerated() { row.orderIndex = index }
        let session = WorkoutSession(
            title: title,
            startedAt: Date(timeIntervalSince1970: Double(day) * 86_400),
            status: status,
            source: .blank,
            syncOwnerTokenIdentifier: owner ?? self.owner,
            loggedExercises: rows
        )
        context.insert(session)
        return session
    }
}
