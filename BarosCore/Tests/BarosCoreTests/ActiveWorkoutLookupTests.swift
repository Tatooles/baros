import SwiftData
import XCTest
@testable import BarosCore

/// Starting and recovering a workout ask the store only for the rows that matter. These tests hold
/// them to the rule they replaced: read every workout, then decide.
@MainActor
final class ActiveWorkoutLookupTests: XCTestCase {
    private let owner = "issuer|a"
    private let otherOwner = "issuer|b"
    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    private var storeURL: URL!
    private var container: ModelContainer!
    private var context: ModelContext!

    // On disk, so a saved row and a context's copy of it can disagree.
    override func setUp() async throws {
        try openStore()
    }

    override func tearDown() async throws {
        closeStore()
    }

    // MARK: - The guard against a second active workout

    func testStartRefusesWhenSeveralWorkoutsAreActive() throws {
        for owners in [[owner, owner], [owner, nil], [nil, nil], [owner, otherOwner], [otherOwner, otherOwner]] {
            for hasUnsavedRow in [false, true] {
                try reopenStore()
                let past = insertWorkout(.completed, owner: owner)
                let template = insertTemplate()
                insertWorkout(.active, owner: owners[0], day: 1)
                if hasUnsavedRow { try context.save() }
                insertWorkout(.active, owner: owners[1], day: 2)
                if !hasUnsavedRow { try context.save() }
                try assertEveryStart(from: past, template, throws: .multipleActiveWorkouts)
            }
        }
    }

    func testStartRefusesAnotherOwnersActiveWorkoutAndResumesAnUnownedOne() throws {
        let past = insertWorkout(.completed, owner: nil)
        // A template is only visible to its own owner.
        let templates = [owner: insertTemplate(), nil: insertTemplate(owner: nil)]
        let workout = insertWorkout(.active, owner: otherOwner, day: 1)
        try context.save()
        for (viewer, template) in templates {
            try assertEveryStart(from: past, template, as: viewer, throws: .anotherOwnerHasActiveWorkout)
        }

        workout.syncOwnerTokenIdentifier = nil
        for (viewer, template) in templates {
            try assertEveryStart(from: past, template, as: viewer, resumes: workout)
        }
    }

    func testTombstonedFinishedAndUnknownWorkoutsNeitherBlockAStartNorRecover() throws {
        insertWorkout(.active, owner: owner, day: 1).markDeleted()
        insertWorkout(.active, owner: otherOwner, day: 2).markDeleted()
        insertWorkout(.discarded, owner: owner, day: 3)
        insertWorkout(.completed, owner: owner, day: 4)
        // A status from a newer version of the app.
        insertWorkout(.active, owner: owner, day: 5).statusRaw = "paused"
        insertWorkout(.active, owner: owner, day: 6).statusRaw = "Active"
        try context.save()

        XCTAssertNil(recovered(as: owner))
        let started = try ActiveWorkoutEngine().startBlankWorkout(ownerTokenIdentifier: owner, context: context)
        XCTAssertEqual(recovered(as: owner), started.id)
        XCTAssertEqual(try activeIDs(in: ModelContext(container)), [started.id])
    }

    func testUnsavedChangesDecideWhatIsActive() throws {
        let past = insertWorkout(.completed, owner: owner)
        let template = insertTemplate()
        let workout = insertWorkout(.completed, owner: owner, day: 1)
        try context.save()

        workout.status = .active
        try assertEveryStart(from: past, template, resumes: workout)
        XCTAssertEqual(recovered(as: owner), workout.id)
        workout.syncOwnerTokenIdentifier = otherOwner
        try assertEveryStart(from: past, template, throws: .anotherOwnerHasActiveWorkout)
        workout.syncOwnerTokenIdentifier = owner
        workout.deletedAt = .now
        try context.save()

        workout.deletedAt = nil
        try assertEveryStart(from: past, template, resumes: workout)
        try context.save()

        let endings: [(WorkoutSession) -> Void] = [
            { $0.status = .discarded }, { $0.deletedAt = .now }, { [context] in context!.delete($0) },
        ]
        for end in endings {
            end(workout)
            XCTAssertNil(recovered(as: owner))
            context.rollback()
            XCTAssertEqual(recovered(as: owner), workout.id)
        }
    }

    // MARK: - Recovery

    func testRecoveryPicksTheNewestActiveWorkoutThisOwnerCanSee() throws {
        insertWorkout(.active, owner: owner, day: 1)
        let mine = insertWorkout(.active, owner: owner, day: 3)
        insertWorkout(.active, owner: nil, day: 2)
        let theirs = insertWorkout(.active, owner: otherOwner, day: 4)
        insertWorkout(.active, owner: owner, day: 5).markDeleted()
        insertWorkout(.completed, owner: owner, day: 6)
        try context.save()

        XCTAssertEqual(recovered(as: owner), mine.id)
        XCTAssertEqual(recovered(as: otherOwner), theirs.id)
        let unowned = insertWorkout(.active, owner: nil, day: 7)
        for viewer in [owner, otherOwner, nil] {
            XCTAssertEqual(recovered(as: viewer), unowned.id)
        }
    }

    // MARK: - Another context, a sync, a failed save

    func testStartSeesWhatAnotherContextSaved() throws {
        let past = insertWorkout(.completed, owner: owner)
        let template = insertTemplate()
        try context.save()
        _ = try context.fetch(FetchDescriptor<WorkoutSession>())

        let elsewhere = ModelContext(container)
        let started = try ActiveWorkoutEngine().startBlankWorkout(ownerTokenIdentifier: owner, context: elsewhere)
        try assertEveryStart(from: past, template, resumes: started)
        XCTAssertEqual(recovered(as: owner), started.id)

        started.syncOwnerTokenIdentifier = otherOwner
        try elsewhere.save()
        try assertEveryStart(from: past, template, throws: .anotherOwnerHasActiveWorkout)

        try ActiveWorkoutEngine().discardWorkout(started, context: elsewhere)
        XCTAssertNil(recovered(as: owner))
    }

    /// This context already holds each row, so its copy is out of date when the lookup runs.
    func testRecoveryFollowsAnotherContextsChangeToALoadedWorkout() throws {
        let changes: [(status: WorkoutSessionStatus, isActive: Bool, change: (WorkoutSession) -> Void)] = [
            (.active, false, { $0.status = .discarded }),
            (.active, false, { $0.deletedAt = .now }),
            (.completed, true, { $0.status = .active }),
            (.active, true, { $0.title = "Renamed" }),
        ]
        for (index, (status, isActive, change)) in changes.enumerated() {
            try reopenStore()
            let workout = insertWorkout(status, owner: owner)
            try context.save()
            XCTAssertEqual(recovered(as: owner), status == .active ? workout.id : nil)

            let elsewhere = ModelContext(container)
            change(try XCTUnwrap(try elsewhere.fetch(FetchDescriptor<WorkoutSession>()).first))
            try elsewhere.save()

            XCTAssertEqual(recovered(as: owner), isActive ? workout.id : nil, "change \(index)")
            XCTAssertEqual(try activeIDs(in: context), isActive ? [workout.id] : [], "change \(index), every workout")
        }
    }

    func testStartingFromAPastWorkoutAnotherContextDeletedIsRefused() throws {
        for keepsAnotherWorkout in [false, true] {
            try reopenStore()
            let past = insertWorkout(.completed, owner: owner)
            if keepsAnotherWorkout { insertWorkout(.completed, owner: owner, day: 1) }
            try context.save()

            let elsewhere = ModelContext(container)
            let pastID = past.id
            for workout in try elsewhere.fetch(FetchDescriptor<WorkoutSession>()) where workout.id == pastID {
                elsewhere.delete(workout)
            }
            try elsewhere.save()

            XCTAssertThrowsError(try ActiveWorkoutEngine().startWorkout(
                fromPast: past, ownerTokenIdentifier: owner, context: context
            )) { XCTAssertEqual($0 as? ActiveWorkoutEngineError, .pastWorkoutUnavailable) }
            XCTAssertEqual(try activeIDs(in: context), [])
        }
    }

    func testStartBetweenSyncPagesSeesThePulledRows() async throws {
        for pulledStatus in ["completed", "active"] {
            try reopenStore()
            let past = insertWorkout(.completed, owner: owner)
            try context.save()
            let pulledID = UUID()
            let client = FakeSyncClient()
            client.fetchResponses = [
                page(sessions: [record(pulledID, status: pulledStatus, serverUpdatedAt: 10)], hasMore: true),
                page(sessions: [record(UUID(), status: "completed", serverUpdatedAt: 20)], hasMore: false),
            ]
            var startedID: UUID?
            client.whileFetchInFlight = { [context, owner] in
                // The first page is saved and the second is on its way.
                guard client.fetchRequests.count == 1 else { return }
                startedID = try? ActiveWorkoutEngine().startWorkout(
                    fromPast: past, ownerTokenIdentifier: owner, context: context!
                ).id
            }

            _ = try await SyncCoordinator(client: client).run(ownerTokenIdentifier: owner, context: context)

            let started = try XCTUnwrap(startedID)
            XCTAssertEqual(started == pulledID, pulledStatus == "active")
            XCTAssertEqual(try activeIDs(in: ModelContext(container)), [started])
            XCTAssertEqual(recovered(as: owner), started)
        }
    }

    func testStartAfterAFailedSaveDoesNotAddASecondActiveWorkout() throws {
        insertWorkout(.completed, owner: owner)
        insertTemplate()
        try context.save()
        let readOnly = try ModelContainer(
            for: Schema(BarosSchema.models), configurations: [ModelConfiguration(url: storeURL, allowsSave: false)]
        )

        for startIndex in 0..<3 {
            let context = ModelContext(readOnly)
            context.autosaveEnabled = false
            let past = try XCTUnwrap(try context.fetch(FetchDescriptor<WorkoutSession>()).first)
            let template = try XCTUnwrap(try context.fetch(FetchDescriptor<WorkoutTemplate>()).first)
            let starts = starts(from: past, template, as: owner, in: context)
            XCTAssertThrowsError(try starts[startIndex]())
            // iOS 26 lists a workout twice after its save fails, when every workout is fetched.
            let unsaved = Set(try activeIDs(in: context))
            XCTAssertEqual(unsaved.count, 1)
            for retry in starts {
                XCTAssertEqual(try retry().id, unsaved.first)
            }
            XCTAssertEqual(Set(try activeIDs(in: context)), unsaved)
        }
    }

    // MARK: - The sets an exercise begins with

    /// The last bench workout is too far back for the newest few to include it, so each action has
    /// to look for the exercise it was given.
    func testEveryActionFindsAnExerciseLastDoneLongAgo() throws {
        for action in 0..<4 {
            try reopenStore()
            let (bench, squat, past) = insertBenchLongAgo()
            let template = WorkoutTemplate(
                name: "Template", entries: [WorkoutTemplateEntry(exercise: squat), WorkoutTemplateEntry(exercise: bench)],
                syncOwnerTokenIdentifier: owner
            )
            context.insert(template)
            try context.save()

            let engine = ActiveWorkoutEngine()
            let workout: WorkoutSession
            switch action {
            case 0:
                workout = try engine.startWorkout(fromPast: past, ownerTokenIdentifier: owner, context: context)
            case 1:
                workout = try engine.startWorkout(fromTemplate: template, ownerTokenIdentifier: owner, context: context)
            case 2:
                workout = try engine.startBlankWorkout(ownerTokenIdentifier: owner, context: context)
                try engine.addExercises([squat, bench], to: workout, ownerTokenIdentifier: owner, context: context)
            default:
                workout = try engine.startBlankWorkout(ownerTokenIdentifier: owner, context: context)
                let added = try engine.addExercises([squat], to: workout, ownerTokenIdentifier: owner, context: context)
                try engine.swapLoggedExercise(added[0], with: bench, ownerTokenIdentifier: owner, context: context)
            }
            XCTAssertEqual(kinds(of: bench, in: workout), [.warmup, .failure], "action \(action)")
        }
    }

    /// One unsaved change at a time to the newest bench row, or to a squat row done after it.
    func testAddedExerciseUsesEachKindOfUnsavedHistoryChange() throws {
        typealias Change = (_ newestBench: LoggedExercise, _ laterSquat: LoggedExercise) -> Void
        let changes: [(name: String, kinds: [SetKind], change: Change)] = [
            ("detached", [.drop], { bench, _ in bench.session = nil }),
            ("unlinked", [.drop], { bench, _ in bench.exercise = nil }),
            ("tombstoned", [.drop], { bench, _ in bench.deletedAt = .now }),
            ("unchecked", [.drop], { bench, _ in bench.sets.forEach { $0.isCompleted = false } }),
            ("other owner", [.drop], { bench, _ in bench.session?.syncOwnerTokenIdentifier = "issuer|b" }),
            ("moved back", [.drop], { [start] bench, _ in bench.session?.startedAt = start.addingTimeInterval(-86_400) }),
            // The store can't match these two by their saved values.
            ("linked", [.working], { bench, squat in squat.exercise = bench.exercise }),
            ("linked and moved", [.working], { [start] bench, squat in
                squat.exercise = bench.exercise
                squat.session?.startedAt = start.addingTimeInterval(86_400 * 80)
            }),
        ]
        for (name, expected, change) in changes {
            try reopenStore()
            let (bench, squat, _) = insertBenchLongAgo()
            let workout = insertWorkout(.active, owner: owner, day: 90)
            try context.save()

            let context = ModelContext(container)
            context.autosaveEnabled = false
            let (benchID, squatID, workoutID) = (bench.id, squat.id, workout.id)
            let rows = try context.fetch(FetchDescriptor<LoggedExercise>())
                .sorted { $0.session!.startedAt < $1.session!.startedAt }
            change(
                try XCTUnwrap(rows.last { $0.exercise?.id == benchID }),
                try XCTUnwrap(rows.first { $0.exercise?.id == squatID })
            )

            let everyWorkout = try context.fetch(FetchDescriptor<WorkoutSession>())
            let sameWorkout = try XCTUnwrap(everyWorkout.first { $0.id == workoutID })
            let sameBench = try XCTUnwrap(try context.fetch(FetchDescriptor<Exercise>()).first { $0.id == benchID })
            let engine = ActiveWorkoutEngine()
            XCTAssertEqual(
                engine.initialSetKinds(for: sameBench, ownerTokenIdentifier: owner, sessions: everyWorkout), expected,
                "\(name), every workout"
            )
            try engine.addExercises([sameBench], to: sameWorkout, ownerTokenIdentifier: owner, context: context)
            XCTAssertEqual(kinds(of: sameBench, in: sameWorkout), expected, name)
        }
    }

    /// Bench as one drop set, then as a warm-up and a failure set, then 20 workouts without it.
    private func insertBenchLongAgo() -> (bench: Exercise, squat: Exercise, first: WorkoutSession) {
        let bench = insertExercise("Bench")
        let squat = insertExercise("Squat")
        let first = insertWorkout(.completed, owner: owner, day: 0, [bench], kinds: [.drop])
        insertWorkout(.completed, owner: owner, day: 1, [bench], kinds: [.warmup, .failure])
        for day in 2..<22 { insertWorkout(.completed, owner: owner, day: Double(day), [squat]) }
        return (bench, squat, first)
    }

    private func kinds(of exercise: Exercise, in workout: WorkoutSession) -> [SetKind]? {
        workout.sortedLoggedExercises.first { $0.exercise?.id == exercise.id }?.sortedSets.map(\.kind)
    }

    // MARK: - Any store

    /// Compares recovery, the start guard, and the sets a start or an added exercise begins with
    /// against reading every workout.
    func testStartsAndRecoveryMatchReadingEveryWorkout() throws {
        var seen: [String: Int] = [:]
        for seed in 0..<12 {
            try reopenStore()
            try checkRandomStore(seed: UInt64(seed), seen: &seen)
        }
        for outcome in ["several", "other owner", "resume", "start", "recovered", "none to recover", "past hidden",
                        "newer kinds", "source kinds", "added found", "added empty"] {
            XCTAssertGreaterThan(seen[outcome] ?? 0, 0, outcome)
        }
    }

    private func checkRandomStore(seed: UInt64, seen: inout [String: Int]) throws {
        var random = LookupGenerator(state: seed)
        func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &random) < percent }
        let owners: [String?] = [owner, otherOwner, nil]
        let exercises = (0..<6).map { insertExercise("Exercise \($0)") }
        var workouts: [WorkoutSession] = []
        for index in 0..<Int.random(in: 1...40, using: &random) {
            let isRare = index % 9 == 0
            let rows = (0..<2).map { _ in exercises[Int.random(in: isRare ? 2..<6 : 0..<2, using: &random)] }
            let kinds = (0..<Int.random(in: 1...3, using: &random)).map { _ in SetKind.allCases.randomElement(using: &random)! }
            let workout = insertWorkout(
                .completed, owner: owners.randomElement(using: &random)!,
                day: Double(Int.random(in: 0..<50, using: &random)), rows, kinds: kinds
            )
            if chance(8) { workout.statusRaw = ["discarded", "paused", ""].randomElement(using: &random)! }
            for row in workout.loggedExercises {
                if chance(12) { row.exercise = nil }
                if chance(8) { row.deletedAt = .now }
                if chance(12) { row.sets.forEach { $0.isCompleted = false } }
                if chance(12) { row.sets[0].deletedAt = .now }
            }
            if chance(10) { workout.deletedAt = .now }
            workouts.append(workout)
        }
        for index in 0..<[0, 0, 1, 1, 1, 2, 3].randomElement(using: &random)! {
            // Half a day off, so no two active workouts share a start time.
            let workout = insertWorkout(.active, owner: owners.randomElement(using: &random)!, day: Double(index * 7) + 0.5)
            if chance(25) { workout.deletedAt = .now }
            workouts.append(workout)
        }
        try context.save()
        try assertMatchesEveryWorkout(in: context, viewers: owners, seed: seed, "saved", seen: &seen)
        try assertMatchesEveryWorkout(in: ModelContext(container), viewers: owners, seed: seed, "new context", seen: &seen)

        for workout in workouts where chance(25) {
            switch Int.random(in: 0..<7, using: &random) {
            case 0: workout.deletedAt = workout.deletedAt == nil ? .now : nil
            case 1: workout.startedAt = start.addingTimeInterval(86_400 * Double.random(in: 60..<70, using: &random))
            case 2: workout.syncOwnerTokenIdentifier = owners.randomElement(using: &random)!
            case 3: workout.loggedExercises.first?.exercise = exercises.randomElement(using: &random)
            case 4: workout.loggedExercises.first?.sets.first?.isCompleted.toggle()
            case 5: workout.loggedExercises.first?.session = nil
            default: workout.status = workout.status == .active ? .completed : .active
            }
        }
        if chance(30) { insertWorkout(.active, owner: owners.randomElement(using: &random)!, day: 80) }
        try assertMatchesEveryWorkout(in: context, viewers: owners, seed: seed, "unsaved edits", seen: &seen)
    }

    private func assertMatchesEveryWorkout(
        in context: ModelContext, viewers: [String?], seed: UInt64, _ phase: String, seen: inout [String: Int]
    ) throws {
        let all = try context.fetch(FetchDescriptor<WorkoutSession>())
        let exercises = try context.fetch(FetchDescriptor<Exercise>())
        let active = all.filter { $0.status == .active && !$0.isDeleted }
        var canStart: String?? = nil
        for viewer in viewers {
            let message = "seed \(seed), \(phase), viewer \(viewer ?? "none")"
            let visibleActive = WorkoutSession.visibleActiveSessions(from: all, ownerTokenIdentifier: viewer)
            let current = visibleActive.max { $0.startedAt < $1.startedAt }
            // Any of them when several started at the same moment: the old rule had no tie-break either.
            let newest = visibleActive.filter { $0.startedAt == current?.startedAt }.map(\.id)
            let recoveredID = recovered(as: viewer, in: context)
            XCTAssertTrue(newest.isEmpty ? recoveredID == nil : newest.contains { $0 == recoveredID }, message)
            seen[current == nil ? "none to recover" : "recovered", default: 0] += 1

            let isBlockedByOther = active.contains { $0.syncOwnerTokenIdentifier != nil && $0.syncOwnerTokenIdentifier != viewer }
            let expected: Result<UUID, ActiveWorkoutEngineError>?
            if active.count > 1 {
                expected = .failure(.multipleActiveWorkouts)
                seen["several", default: 0] += 1
            } else if isBlockedByOther {
                expected = .failure(.anotherOwnerHasActiveWorkout)
                seen["other owner", default: 0] += 1
            } else if let current {
                expected = .success(current.id)
                seen["resume", default: 0] += 1
            } else {
                expected = nil
                canStart = .some(viewer)
                seen["start", default: 0] += 1
            }
            if let expected {
                let result = Result { try ActiveWorkoutEngine().startBlankWorkout(ownerTokenIdentifier: viewer, context: context).id }
                    .mapError { $0 as! ActiveWorkoutEngineError }
                XCTAssertEqual(result, expected, message)
            }

            let visible = Set(WorkoutSession.visibleCompletedSessions(from: all, ownerTokenIdentifier: viewer).map(\.id))
            for past in all where !visible.contains(past.id) {
                XCTAssertThrowsError(try ActiveWorkoutEngine().startWorkout(
                    fromPast: past, ownerTokenIdentifier: viewer, context: context
                ), message) { XCTAssertEqual($0 as? ActiveWorkoutEngineError, .pastWorkoutUnavailable, message) }
                seen["past hidden", default: 0] += 1
            }

            for past in all where visible.contains(past.id) {
                let deciding = try PreviousSetPerformance.decidingSessions(
                    for: past.sortedLoggedExercises.map(ExerciseHistoryRoute.init(loggedExercise:)),
                    sourceSessionID: past.id, ownerTokenIdentifier: viewer, context: context
                )
                let kinds = PreviousSetPerformance.newerCompletedSetKindsByExerciseID(
                    for: past, in: all, ownerTokenIdentifier: viewer
                )
                XCTAssertEqual(PreviousSetPerformance.newerCompletedSetKindsByExerciseID(
                    for: past, in: deciding, ownerTokenIdentifier: viewer
                ), kinds, message)
                seen[kinds.isEmpty ? "source kinds" : "newer kinds", default: 0] += 1
            }
            let engine = ActiveWorkoutEngine()
            let deciding = try PreviousSetPerformance.decidingSessions(
                for: exercises.map(ExerciseHistoryRoute.init(exercise:)), ownerTokenIdentifier: viewer, context: context
            )
            for exercise in exercises {
                let kinds = PreviousSetPerformance.lastCompletedSetKinds(
                    for: ExerciseHistoryRoute(exercise: exercise), in: all, ownerTokenIdentifier: viewer
                )
                XCTAssertEqual(
                    engine.initialSetKinds(for: exercise, ownerTokenIdentifier: viewer, sessions: deciding),
                    kinds.isEmpty ? [.working] : kinds, message
                )
                seen[kinds.isEmpty ? "added empty" : "added found", default: 0] += 1
            }
        }

        // Last, because a real start saves the context. A later phase has to begin from the same
        // rows, so the new workout goes again.
        guard let viewer = canStart else { return }
        let past = WorkoutSession.visibleCompletedSessions(from: all, ownerTokenIdentifier: viewer).min { $0.startedAt < $1.startedAt }
        guard let past else { return }
        let newerKinds = PreviousSetPerformance.newerCompletedSetKindsByExerciseID(for: past, in: all, ownerTokenIdentifier: viewer)
        let expectedKinds = past.sortedLoggedExercises.map { newerKinds[$0.id] ?? $0.sortedSets.map(\.kind) }
        let started = try ActiveWorkoutEngine().startWorkout(fromPast: past, ownerTokenIdentifier: viewer, context: context)
        XCTAssertEqual(started.sortedLoggedExercises.map { $0.sortedSets.map(\.kind) }, expectedKinds, "seed \(seed), \(phase)")
        XCTAssertEqual(try activeIDs(in: context), [started.id])
        context.delete(started)
        try context.save()
    }

    // MARK: - Helpers

    private func openStore() throws {
        storeURL = FileManager.default.temporaryDirectory.appendingPathComponent("active-lookups-\(UUID().uuidString).store")
        container = try SwiftDataTestSupport.makeDiskBackedContainer(storeURL: storeURL)
        context = ModelContext(container)
        context.autosaveEnabled = false
    }

    private func closeStore() {
        context = nil
        container = nil
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: storeURL.path + suffix)
        }
    }

    private func reopenStore() throws {
        closeStore()
        try openStore()
    }

    private func recovered(as viewer: String?, in context: ModelContext? = nil) -> UUID? {
        let engine = ActiveWorkoutEngine()
        engine.loadActiveSession(ownerTokenIdentifier: viewer, context: context ?? self.context)
        XCTAssertNil(engine.lastErrorMessage)
        return engine.activeSessionID
    }

    /// Reads every workout, as the lookups under test don't.
    private func activeIDs(in context: ModelContext) throws -> [UUID] {
        try context.fetch(FetchDescriptor<WorkoutSession>()).filter { $0.status == .active && !$0.isDeleted }.map(\.id)
    }

    private func starts(
        from past: WorkoutSession, _ template: WorkoutTemplate, as viewer: String?, in context: ModelContext
    ) -> [() throws -> WorkoutSession] {
        let engine = ActiveWorkoutEngine()
        return [
            { try engine.startBlankWorkout(ownerTokenIdentifier: viewer, context: context) },
            { try engine.startWorkout(fromPast: past, ownerTokenIdentifier: viewer, context: context) },
            { try engine.startWorkout(fromTemplate: template, ownerTokenIdentifier: viewer, context: context) },
        ]
    }

    private func assertEveryStart(
        from past: WorkoutSession, _ template: WorkoutTemplate, as viewer: String? = "issuer|a",
        throws expected: ActiveWorkoutEngineError, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let before = try activeIDs(in: context)
        for start in starts(from: past, template, as: viewer, in: context) {
            XCTAssertThrowsError(try start(), file: file, line: line) {
                XCTAssertEqual($0 as? ActiveWorkoutEngineError, expected, file: file, line: line)
            }
        }
        XCTAssertEqual(Set(try activeIDs(in: context)), Set(before), file: file, line: line)
    }

    private func assertEveryStart(
        from past: WorkoutSession, _ template: WorkoutTemplate, as viewer: String? = "issuer|a",
        resumes expected: WorkoutSession, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        for start in starts(from: past, template, as: viewer, in: context) {
            XCTAssertEqual(try start().id, expected.id, file: file, line: line)
        }
        XCTAssertEqual(try activeIDs(in: context), [expected.id], file: file, line: line)
    }

    private func insertExercise(_ name: String) -> Exercise {
        let exercise = Exercise(
            name: name, category: .strength, equipment: .barbell, primaryMuscleGroup: .chest, syncOwnerTokenIdentifier: owner
        )
        context.insert(exercise)
        return exercise
    }

    @discardableResult
    private func insertTemplate(owner: String? = "issuer|a") -> WorkoutTemplate {
        let template = WorkoutTemplate(name: "Template", entries: [], syncOwnerTokenIdentifier: owner)
        context.insert(template)
        return template
    }

    @discardableResult
    private func insertWorkout(
        _ status: WorkoutSessionStatus, owner: String?, day: Double = 0,
        _ exercises: [Exercise] = [], kinds: [SetKind] = [.working]
    ) -> WorkoutSession {
        let workout = WorkoutSession(
            title: "Workout", startedAt: start.addingTimeInterval(day * 86_400), status: status, source: .blank,
            syncOwnerTokenIdentifier: owner
        )
        context.insert(workout)
        for (index, exercise) in exercises.enumerated() {
            let row = LoggedExercise(orderIndex: index, exercise: exercise)
            context.insert(row)
            row.session = workout
            for (setIndex, kind) in kinds.enumerated() {
                let set = LoggedSet(orderIndex: setIndex, weight: 100, reps: 5, kind: kind, isCompleted: true)
                context.insert(set)
                set.loggedExercise = row
            }
        }
        return workout
    }

    private func page(sessions: [WorkoutSessionSyncRecord], hasMore: Bool) -> SyncFetchChangesResponse {
        SyncFetchChangesResponse(
            userSettings: [], exercises: [], workoutSessions: sessions, loggedExercises: [], loggedSets: [],
            cursors: SyncChangeCursors(
                userSettings: 0, exercises: 0, workoutSessions: sessions.map(\.serverUpdatedAt).max() ?? 0
            ),
            hasMore: SyncHasMore(userSettings: false, exercises: false, workoutSessions: hasMore)
        )
    }

    private func record(_ id: UUID, status: String, serverUpdatedAt: Double) -> WorkoutSessionSyncRecord {
        WorkoutSessionSyncRecord(
            clientId: id.uuidString.lowercased(), createdAt: 10, updatedAt: 20, deletedAt: nil,
            serverUpdatedAt: serverUpdatedAt, title: "Pulled", startedAt: 100, endedAt: 200, durationSeconds: 100,
            notes: "", referenceNotes: nil, statusRaw: status, sourceRaw: "blank", sourceSessionID: nil, healthLinkID: nil
        )
    }

    private struct LookupGenerator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }
}
