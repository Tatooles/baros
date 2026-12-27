import SwiftData
import XCTest
@testable import BarosCore

@MainActor
final class PreviousSetPerformanceTests: XCTestCase {
    func testOutOfPolicyPreviousSetValuesDisplayAsRecoverableBlank() {
        let previous = PreviousSetPerformance(weight: 10_001, reps: 1_001)

        XCTAssertEqual(previous.displayText(weightUnit: .pounds), "—")
    }

    func testReturnsLastCompletedSessionSetsByIndex() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .chest
        )
        context.insert(exercise)

        try insertCompletedSession(
            startedAt: Date(timeIntervalSince1970: 100),
            exercise: exercise,
            sets: [(135, 10), (145, 8)],
            in: context
        )
        try insertCompletedSession(
            startedAt: Date(timeIntervalSince1970: 200),
            exercise: exercise,
            sets: [(155, 6), (160, 5), (165, 3)],
            in: context
        )

        let active = WorkoutSession(
            title: "Today",
            startedAt: Date(timeIntervalSince1970: 300),
            status: .active,
            source: .blank
        )
        let activeLogged = LoggedExercise(orderIndex: 0, exercise: exercise)
        active.loggedExercises.append(activeLogged)
        context.insert(active)
        context.insert(activeLogged)
        for (index, pair) in [(225.0, 1), (230.0, 1), (235.0, 1)].enumerated() {
            let set = LoggedSet(
                orderIndex: index,
                weight: pair.0,
                reps: pair.1,
                kind: .working,
                isCompleted: true,
                completedAt: active.startedAt
            )
            activeLogged.sets.append(set)
            context.insert(set)
        }
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let previous = PreviousSetPerformance.lastCompletedSets(
            for: activeLogged,
            in: sessions,
            ownerTokenIdentifier: nil
        )

        XCTAssertEqual(previous, [
            PreviousSetPerformance(weight: 155, reps: 6),
            PreviousSetPerformance(weight: 160, reps: 5),
            PreviousSetPerformance(weight: 165, reps: 3),
        ])
    }

    func testReturnsEmptyWhenNoHistory() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Squat",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .quads
        )
        context.insert(exercise)
        let active = WorkoutSession(title: "Today", startedAt: .now, status: .active, source: .blank)
        let logged = LoggedExercise(orderIndex: 0, exercise: exercise)
        active.loggedExercises.append(logged)
        context.insert(active)
        context.insert(logged)
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertTrue(
            PreviousSetPerformance.lastCompletedSets(for: logged, in: sessions, ownerTokenIdentifier: nil).isEmpty
        )
    }

    func testUsesOnlyFirstMatchingLoggedExerciseFromPreviousSession() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .chest
        )
        context.insert(exercise)

        let previousSession = WorkoutSession(
            title: "Duplicate Bench",
            startedAt: Date(timeIntervalSince1970: 100),
            status: .completed,
            source: .blank
        )
        let firstPrevious = LoggedExercise(orderIndex: 0, exercise: exercise)
        firstPrevious.sets.append(
            LoggedSet(orderIndex: 0, weight: 185, reps: 5, isCompleted: true, completedAt: previousSession.startedAt)
        )
        let secondPrevious = LoggedExercise(orderIndex: 1, exercise: exercise)
        secondPrevious.sets.append(
            LoggedSet(orderIndex: 0, weight: 195, reps: 3, isCompleted: true, completedAt: previousSession.startedAt)
        )
        previousSession.loggedExercises.append(contentsOf: [firstPrevious, secondPrevious])
        context.insert(previousSession)
        context.insert(firstPrevious)
        context.insert(secondPrevious)

        let active = WorkoutSession(
            title: "Today",
            startedAt: Date(timeIntervalSince1970: 200),
            status: .active,
            source: .blank
        )
        let activeLogged = LoggedExercise(orderIndex: 0, exercise: exercise)
        active.loggedExercises.append(activeLogged)
        context.insert(active)
        context.insert(activeLogged)
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let previous = PreviousSetPerformance.lastCompletedSets(
            for: activeLogged,
            in: sessions,
            ownerTokenIdentifier: nil
        )

        XCTAssertEqual(previous, [
            PreviousSetPerformance(weight: 185, reps: 5),
        ])
    }

    func testBatchLookupUsesSinglePreviousEntryPerActiveExercise() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let bench = Exercise(
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .chest
        )
        let squat = Exercise(
            name: "Back Squat",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .quads
        )
        context.insert(bench)
        context.insert(squat)

        let previousSession = WorkoutSession(
            title: "Past",
            startedAt: Date(timeIntervalSince1970: 100),
            status: .completed,
            source: .blank
        )
        let firstBench = LoggedExercise(orderIndex: 0, exercise: bench)
        firstBench.sets.append(
            LoggedSet(orderIndex: 0, weight: 185, reps: 5, isCompleted: true, completedAt: previousSession.startedAt)
        )
        let secondBench = LoggedExercise(orderIndex: 1, exercise: bench)
        secondBench.sets.append(
            LoggedSet(orderIndex: 0, weight: 195, reps: 3, isCompleted: true, completedAt: previousSession.startedAt)
        )
        let previousSquat = LoggedExercise(orderIndex: 2, exercise: squat)
        previousSquat.sets.append(
            LoggedSet(orderIndex: 0, weight: 225, reps: 8, isCompleted: true, completedAt: previousSession.startedAt)
        )
        previousSession.loggedExercises.append(contentsOf: [firstBench, secondBench, previousSquat])
        context.insert(previousSession)
        context.insert(firstBench)
        context.insert(secondBench)
        context.insert(previousSquat)

        let active = WorkoutSession(
            title: "Today",
            startedAt: Date(timeIntervalSince1970: 200),
            status: .active,
            source: .blank
        )
        let activeBench = LoggedExercise(orderIndex: 0, exercise: bench)
        let activeSquat = LoggedExercise(orderIndex: 1, exercise: squat)
        active.loggedExercises.append(contentsOf: [activeBench, activeSquat])
        context.insert(active)
        context.insert(activeBench)
        context.insert(activeSquat)
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let lookup = PreviousSetPerformance.lastCompletedSetsByExerciseID(
            for: active.sortedLoggedExercises,
            in: sessions,
            ownerTokenIdentifier: nil
        )

        XCTAssertEqual(lookup[activeBench.id], [
            PreviousSetPerformance(weight: 185, reps: 5),
        ])
        XCTAssertEqual(lookup[activeSquat.id], [
            PreviousSetPerformance(weight: 225, reps: 8),
        ])
    }

    func testBatchLookupContinuesAcrossSessionsUntilAllRoutesAreFound() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let bench = Exercise(
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .chest
        )
        let squat = Exercise(
            name: "Back Squat",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .quads
        )
        context.insert(bench)
        context.insert(squat)

        try insertCompletedSession(
            startedAt: Date(timeIntervalSince1970: 100),
            exercise: squat,
            sets: [(225, 8)],
            in: context
        )
        try insertCompletedSession(
            startedAt: Date(timeIntervalSince1970: 200),
            exercise: bench,
            sets: [(185, 5)],
            in: context
        )

        let active = WorkoutSession(
            title: "Today",
            startedAt: Date(timeIntervalSince1970: 300),
            status: .active,
            source: .blank
        )
        let activeBench = LoggedExercise(orderIndex: 0, exercise: bench)
        let activeSquat = LoggedExercise(orderIndex: 1, exercise: squat)
        active.loggedExercises.append(contentsOf: [activeBench, activeSquat])
        context.insert(active)
        context.insert(activeBench)
        context.insert(activeSquat)
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let lookup = PreviousSetPerformance.lastCompletedSetsByExerciseID(
            for: active.sortedLoggedExercises,
            in: sessions,
            ownerTokenIdentifier: nil
        )

        XCTAssertEqual(lookup[activeBench.id], [
            PreviousSetPerformance(weight: 185, reps: 5),
        ])
        XCTAssertEqual(lookup[activeSquat.id], [
            PreviousSetPerformance(weight: 225, reps: 8),
        ])
    }

    func testPastWorkoutLookupUsesSessionNewerThanSource() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .chest
        )
        context.insert(exercise)

        let selectedSource = WorkoutSession(
            title: "Selected Past Workout",
            startedAt: Date(timeIntervalSince1970: 100),
            status: .completed,
            source: .blank
        )
        let selectedLogged = LoggedExercise(orderIndex: 0, exercise: exercise)
        let selectedSet = LoggedSet(
            orderIndex: 0,
            weight: 185,
            reps: 5,
            isCompleted: true,
            completedAt: selectedSource.startedAt
        )
        selectedLogged.sets.append(selectedSet)
        selectedSource.loggedExercises.append(selectedLogged)
        context.insert(selectedSource)
        context.insert(selectedLogged)

        let newerSession = WorkoutSession(
            title: "Newer Workout",
            startedAt: Date(timeIntervalSince1970: 200),
            status: .completed,
            source: .blank
        )
        let newerLogged = LoggedExercise(orderIndex: 0, exercise: exercise)
        newerLogged.sets.append(
            LoggedSet(orderIndex: 0, weight: 225, reps: 3, isCompleted: true, completedAt: newerSession.startedAt)
        )
        newerSession.loggedExercises.append(newerLogged)
        context.insert(newerSession)
        context.insert(newerLogged)

        let active = WorkoutSession(
            title: "Today",
            startedAt: Date(timeIntervalSince1970: 300),
            status: .active,
            source: .pastWorkout,
            sourceSessionID: selectedSource.id
        )
        let activeLogged = LoggedExercise(
            orderIndex: 0,
            exercise: exercise,
            sourceLoggedExerciseID: selectedLogged.id
        )
        activeLogged.sets.append(LoggedSet(orderIndex: 0, sourceLoggedSetID: selectedSet.id))
        active.loggedExercises.append(activeLogged)
        context.insert(active)
        context.insert(activeLogged)
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let lookup = PreviousSetPerformance.lastCompletedSetsByExerciseID(
            for: active.sortedLoggedExercises,
            in: sessions,
            ownerTokenIdentifier: nil,
            sourceSessionID: active.sourceSessionID
        )

        XCTAssertEqual(lookup[activeLogged.id], [
            PreviousSetPerformance(weight: 225, reps: 3),
        ])
    }

    func testPastWorkoutLookupAlignsNewerSessionSetsBySourcePositionAfterRowDeleted() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Matrix Ab Crunch",
            category: .strength,
            equipment: .machine,
            primaryMuscleGroup: .core
        )
        context.insert(exercise)

        let source = WorkoutSession(
            title: "Arms",
            startedAt: Date(timeIntervalSince1970: 100),
            status: .completed,
            source: .blank
        )
        let sourceLogged = LoggedExercise(orderIndex: 0, exercise: exercise)
        let sourceSets = (0..<3).map { index in
            LoggedSet(orderIndex: index, weight: 130, reps: 15, isCompleted: true, completedAt: source.startedAt)
        }
        sourceLogged.sets.append(contentsOf: sourceSets)
        source.loggedExercises.append(sourceLogged)
        context.insert(source)
        context.insert(sourceLogged)

        let newer = WorkoutSession(
            title: "Lower",
            startedAt: Date(timeIntervalSince1970: 200),
            status: .completed,
            source: .blank
        )
        let newerLogged = LoggedExercise(orderIndex: 0, exercise: exercise)
        newerLogged.sets.append(contentsOf: [
            LoggedSet(orderIndex: 0, weight: 140, reps: 15, isCompleted: true, completedAt: newer.startedAt),
            LoggedSet(orderIndex: 1, weight: 145, reps: 12, isCompleted: true, completedAt: newer.startedAt),
        ])
        newer.loggedExercises.append(newerLogged)
        context.insert(newer)
        context.insert(newerLogged)

        let active = WorkoutSession(
            title: "Arms",
            startedAt: Date(timeIntervalSince1970: 300),
            status: .active,
            source: .pastWorkout,
            sourceSessionID: source.id
        )
        let activeLogged = LoggedExercise(
            orderIndex: 0,
            exercise: exercise,
            sourceLoggedExerciseID: sourceLogged.id
        )
        activeLogged.sets.append(contentsOf: [
            LoggedSet(orderIndex: 0, sourceLoggedSetID: sourceSets[1].id),
            LoggedSet(orderIndex: 1, sourceLoggedSetID: sourceSets[2].id),
        ])
        active.loggedExercises.append(activeLogged)
        context.insert(active)
        context.insert(activeLogged)
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let lookup = PreviousSetPerformance.lastCompletedSetsByExerciseID(
            for: active.sortedLoggedExercises,
            in: sessions,
            ownerTokenIdentifier: nil,
            sourceSessionID: active.sourceSessionID
        )

        XCTAssertEqual(lookup[activeLogged.id], [
            PreviousSetPerformance(weight: 145, reps: 12),
            PreviousSetPerformance(weight: nil, reps: nil),
        ])
    }

    func testPastWorkoutLookupPreservesDuplicateSourceExerciseEntries() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .chest
        )
        context.insert(exercise)

        let selectedSource = WorkoutSession(
            title: "Selected Past Workout",
            startedAt: Date(timeIntervalSince1970: 100),
            status: .completed,
            source: .blank
        )
        let firstSourceBench = LoggedExercise(orderIndex: 0, exercise: exercise)
        let firstSourceSet = LoggedSet(
            orderIndex: 0,
            weight: 185,
            reps: 5,
            isCompleted: true,
            completedAt: selectedSource.startedAt
        )
        firstSourceBench.sets.append(firstSourceSet)
        let secondSourceBench = LoggedExercise(orderIndex: 1, exercise: exercise)
        let secondSourceSet = LoggedSet(
            orderIndex: 0,
            weight: 195,
            reps: 3,
            isCompleted: true,
            completedAt: selectedSource.startedAt
        )
        secondSourceBench.sets.append(secondSourceSet)
        selectedSource.loggedExercises.append(contentsOf: [firstSourceBench, secondSourceBench])
        context.insert(selectedSource)
        context.insert(firstSourceBench)
        context.insert(secondSourceBench)

        let active = WorkoutSession(
            title: "Today",
            startedAt: Date(timeIntervalSince1970: 200),
            status: .active,
            source: .pastWorkout,
            sourceSessionID: selectedSource.id
        )
        let firstActiveBench = LoggedExercise(
            orderIndex: 0,
            exercise: exercise,
            sourceLoggedExerciseID: firstSourceBench.id
        )
        firstActiveBench.sets.append(LoggedSet(orderIndex: 0, sourceLoggedSetID: firstSourceSet.id))
        let secondActiveBench = LoggedExercise(
            orderIndex: 1,
            exercise: exercise,
            sourceLoggedExerciseID: secondSourceBench.id
        )
        secondActiveBench.sets.append(LoggedSet(orderIndex: 0, sourceLoggedSetID: secondSourceSet.id))
        active.loggedExercises.append(contentsOf: [firstActiveBench, secondActiveBench])
        context.insert(active)
        context.insert(firstActiveBench)
        context.insert(secondActiveBench)
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let lookup = PreviousSetPerformance.lastCompletedSetsByExerciseID(
            for: active.sortedLoggedExercises,
            in: sessions,
            ownerTokenIdentifier: nil,
            sourceSessionID: active.sourceSessionID
        )

        XCTAssertEqual(lookup[firstActiveBench.id], [
            PreviousSetPerformance(weight: 185, reps: 5),
        ])
        XCTAssertEqual(lookup[secondActiveBench.id], [
            PreviousSetPerformance(weight: 195, reps: 3),
        ])
    }

    func testPastWorkoutLookupKeepsSourceSetValuesAfterEarlierSetDeleted() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .chest
        )
        context.insert(exercise)

        let selectedSource = WorkoutSession(
            title: "Selected Past Workout",
            startedAt: Date(timeIntervalSince1970: 100),
            status: .completed,
            source: .blank
        )
        let sourceLogged = LoggedExercise(orderIndex: 0, exercise: exercise)
        let firstSourceSet = LoggedSet(
            orderIndex: 0, weight: 100, reps: 5, isCompleted: true, completedAt: selectedSource.startedAt
        )
        let secondSourceSet = LoggedSet(
            orderIndex: 1, weight: 110, reps: 3, isCompleted: true, completedAt: selectedSource.startedAt
        )
        let thirdSourceSet = LoggedSet(
            orderIndex: 2, weight: 120, reps: 1, isCompleted: true, completedAt: selectedSource.startedAt
        )
        sourceLogged.sets.append(contentsOf: [firstSourceSet, secondSourceSet, thirdSourceSet])
        selectedSource.loggedExercises.append(sourceLogged)
        context.insert(selectedSource)
        context.insert(sourceLogged)

        let active = WorkoutSession(
            title: "Today",
            startedAt: Date(timeIntervalSince1970: 200),
            status: .active,
            source: .pastWorkout,
            sourceSessionID: selectedSource.id
        )
        let activeLogged = LoggedExercise(
            orderIndex: 0,
            exercise: exercise,
            sourceLoggedExerciseID: sourceLogged.id
        )
        let secondActiveSet = LoggedSet(orderIndex: 0, sourceLoggedSetID: secondSourceSet.id)
        let thirdActiveSet = LoggedSet(orderIndex: 1, sourceLoggedSetID: thirdSourceSet.id)
        activeLogged.sets.append(contentsOf: [secondActiveSet, thirdActiveSet])
        active.loggedExercises.append(activeLogged)
        context.insert(active)
        context.insert(activeLogged)
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let lookup = PreviousSetPerformance.lastCompletedSetsByExerciseID(
            for: active.sortedLoggedExercises,
            in: sessions,
            ownerTokenIdentifier: nil,
            sourceSessionID: active.sourceSessionID
        )

        XCTAssertEqual(lookup[activeLogged.id], [
            PreviousSetPerformance(weight: 110, reps: 3),
            PreviousSetPerformance(weight: 120, reps: 1),
        ])
    }

    func testPastWorkoutLookupTreatsSetAddedAfterCloningAsHavingNoPrevious() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .chest
        )
        context.insert(exercise)

        let selectedSource = WorkoutSession(
            title: "Selected Past Workout",
            startedAt: Date(timeIntervalSince1970: 100),
            status: .completed,
            source: .blank
        )
        let sourceLogged = LoggedExercise(orderIndex: 0, exercise: exercise)
        let firstSourceSet = LoggedSet(
            orderIndex: 0, weight: 100, reps: 5, isCompleted: true, completedAt: selectedSource.startedAt
        )
        let secondSourceSet = LoggedSet(
            orderIndex: 1, weight: 110, reps: 3, isCompleted: true, completedAt: selectedSource.startedAt
        )
        let thirdSourceSet = LoggedSet(
            orderIndex: 2, weight: 120, reps: 1, isCompleted: true, completedAt: selectedSource.startedAt
        )
        sourceLogged.sets.append(contentsOf: [firstSourceSet, secondSourceSet, thirdSourceSet])
        selectedSource.loggedExercises.append(sourceLogged)
        context.insert(selectedSource)
        context.insert(sourceLogged)

        let active = WorkoutSession(
            title: "Today",
            startedAt: Date(timeIntervalSince1970: 200),
            status: .active,
            source: .pastWorkout,
            sourceSessionID: selectedSource.id
        )
        let activeLogged = LoggedExercise(
            orderIndex: 0,
            exercise: exercise,
            sourceLoggedExerciseID: sourceLogged.id
        )
        let firstActiveSet = LoggedSet(orderIndex: 0, sourceLoggedSetID: firstSourceSet.id)
        let secondActiveSet = LoggedSet(orderIndex: 1, sourceLoggedSetID: secondSourceSet.id)
        let addedActiveSet = LoggedSet(orderIndex: 2)
        activeLogged.sets.append(contentsOf: [firstActiveSet, secondActiveSet, addedActiveSet])
        active.loggedExercises.append(activeLogged)
        context.insert(active)
        context.insert(activeLogged)
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let lookup = PreviousSetPerformance.lastCompletedSetsByExerciseID(
            for: active.sortedLoggedExercises,
            in: sessions,
            ownerTokenIdentifier: nil,
            sourceSessionID: active.sourceSessionID
        )

        XCTAssertEqual(lookup[activeLogged.id], [
            PreviousSetPerformance(weight: 100, reps: 5),
            PreviousSetPerformance(weight: 110, reps: 3),
        ])
    }

    func testPastWorkoutLookupDoesNotReuseSourceSetsAfterAllClonedSetsAreDeleted() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .chest
        )
        context.insert(exercise)

        let selectedSource = WorkoutSession(
            title: "Selected Past Workout",
            startedAt: Date(timeIntervalSince1970: 100),
            status: .completed,
            source: .blank
        )
        let sourceLogged = LoggedExercise(orderIndex: 0, exercise: exercise)
        sourceLogged.sets.append(contentsOf: [
            LoggedSet(orderIndex: 0, weight: 100, reps: 5, isCompleted: true, completedAt: selectedSource.startedAt),
            LoggedSet(orderIndex: 1, weight: 110, reps: 3, isCompleted: true, completedAt: selectedSource.startedAt),
        ])
        selectedSource.loggedExercises.append(sourceLogged)
        context.insert(selectedSource)
        context.insert(sourceLogged)

        let active = WorkoutSession(
            title: "Today",
            startedAt: Date(timeIntervalSince1970: 200),
            status: .active,
            source: .pastWorkout,
            sourceSessionID: selectedSource.id
        )
        let activeLogged = LoggedExercise(
            orderIndex: 0,
            exercise: exercise,
            sourceLoggedExerciseID: sourceLogged.id
        )
        activeLogged.sets.append(LoggedSet(orderIndex: 0))
        active.loggedExercises.append(activeLogged)
        context.insert(active)
        context.insert(activeLogged)
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let lookup = PreviousSetPerformance.lastCompletedSetsByExerciseID(
            for: active.sortedLoggedExercises,
            in: sessions,
            ownerTokenIdentifier: nil,
            sourceSessionID: active.sourceSessionID
        )

        XCTAssertEqual(lookup[activeLogged.id], [])
    }

    func testPastWorkoutLookupUsesHistoryForExerciseAddedAfterCloning() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .chest
        )
        context.insert(exercise)

        let selectedSource = WorkoutSession(
            title: "Selected Past Workout",
            startedAt: Date(timeIntervalSince1970: 100),
            status: .completed,
            source: .blank
        )
        let sourceBench = LoggedExercise(orderIndex: 0, exercise: exercise)
        let sourceBenchSet = LoggedSet(
            orderIndex: 0, weight: 185, reps: 5, isCompleted: true, completedAt: selectedSource.startedAt
        )
        sourceBench.sets.append(sourceBenchSet)
        selectedSource.loggedExercises.append(sourceBench)
        context.insert(selectedSource)
        context.insert(sourceBench)

        let newerSession = WorkoutSession(
            title: "Newer Workout",
            startedAt: Date(timeIntervalSince1970: 200),
            status: .completed,
            source: .blank
        )
        let newerBench = LoggedExercise(orderIndex: 0, exercise: exercise)
        newerBench.sets.append(
            LoggedSet(orderIndex: 0, weight: 225, reps: 3, isCompleted: true, completedAt: newerSession.startedAt)
        )
        newerSession.loggedExercises.append(newerBench)
        context.insert(newerSession)
        context.insert(newerBench)

        let active = WorkoutSession(
            title: "Today",
            startedAt: Date(timeIntervalSince1970: 300),
            status: .active,
            source: .pastWorkout,
            sourceSessionID: selectedSource.id
        )
        let clonedBench = LoggedExercise(
            orderIndex: 0,
            exercise: exercise,
            sourceLoggedExerciseID: sourceBench.id
        )
        clonedBench.sets.append(LoggedSet(orderIndex: 0, sourceLoggedSetID: sourceBenchSet.id))
        let addedBench = LoggedExercise(orderIndex: 1, exercise: exercise)
        addedBench.sets.append(LoggedSet(orderIndex: 0))
        active.loggedExercises.append(contentsOf: [clonedBench, addedBench])
        context.insert(active)
        context.insert(clonedBench)
        context.insert(addedBench)
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let lookup = PreviousSetPerformance.lastCompletedSetsByExerciseID(
            for: active.sortedLoggedExercises,
            in: sessions,
            ownerTokenIdentifier: nil,
            sourceSessionID: active.sourceSessionID
        )

        XCTAssertEqual(lookup[clonedBench.id], [
            PreviousSetPerformance(weight: 225, reps: 3),
        ])
        XCTAssertEqual(lookup[addedBench.id], [
            PreviousSetPerformance(weight: 225, reps: 3),
        ])
    }

    func testPastWorkoutLookupUsesHistoryAfterAllClonedExercisesAreDeletedAndExerciseIsReadded() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .chest
        )
        context.insert(exercise)

        let selectedSource = WorkoutSession(
            title: "Selected Past Workout",
            startedAt: Date(timeIntervalSince1970: 100),
            status: .completed,
            source: .blank
        )
        let sourceBench = LoggedExercise(orderIndex: 0, exercise: exercise)
        sourceBench.sets.append(
            LoggedSet(orderIndex: 0, weight: 185, reps: 5, isCompleted: true, completedAt: selectedSource.startedAt)
        )
        selectedSource.loggedExercises.append(sourceBench)
        context.insert(selectedSource)
        context.insert(sourceBench)

        let newerSession = WorkoutSession(
            title: "Newer Workout",
            startedAt: Date(timeIntervalSince1970: 200),
            status: .completed,
            source: .blank
        )
        let newerBench = LoggedExercise(orderIndex: 0, exercise: exercise)
        newerBench.sets.append(
            LoggedSet(orderIndex: 0, weight: 225, reps: 3, isCompleted: true, completedAt: newerSession.startedAt)
        )
        newerSession.loggedExercises.append(newerBench)
        context.insert(newerSession)
        context.insert(newerBench)

        let active = WorkoutSession(
            title: "Today",
            startedAt: Date(timeIntervalSince1970: 300),
            status: .active,
            source: .pastWorkout,
            sourceSessionID: selectedSource.id
        )
        let readdedBench = LoggedExercise(orderIndex: 0, exercise: exercise)
        readdedBench.sets.append(LoggedSet(orderIndex: 0))
        active.loggedExercises.append(readdedBench)
        context.insert(active)
        context.insert(readdedBench)
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let lookup = PreviousSetPerformance.lastCompletedSetsByExerciseID(
            for: active.sortedLoggedExercises,
            in: sessions,
            ownerTokenIdentifier: nil,
            sourceSessionID: active.sourceSessionID
        )

        XCTAssertEqual(lookup[readdedBench.id], [
            PreviousSetPerformance(weight: 225, reps: 3),
        ])
    }

    func testPastWorkoutLookupUsesStableSourceExerciseAfterReorderAndDelete() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .chest
        )
        context.insert(exercise)

        let selectedSource = WorkoutSession(
            title: "Selected Past Workout",
            startedAt: Date(timeIntervalSince1970: 100),
            status: .completed,
            source: .blank
        )
        let firstSourceBench = LoggedExercise(orderIndex: 0, exercise: exercise)
        let firstSourceSet = LoggedSet(
            orderIndex: 0,
            weight: 185,
            reps: 5,
            isCompleted: true,
            completedAt: selectedSource.startedAt
        )
        firstSourceBench.sets.append(firstSourceSet)
        let secondSourceBench = LoggedExercise(orderIndex: 1, exercise: exercise)
        let secondSourceSet = LoggedSet(
            orderIndex: 0,
            weight: 195,
            reps: 3,
            isCompleted: true,
            completedAt: selectedSource.startedAt
        )
        secondSourceBench.sets.append(secondSourceSet)
        selectedSource.loggedExercises.append(contentsOf: [firstSourceBench, secondSourceBench])
        context.insert(selectedSource)
        context.insert(firstSourceBench)
        context.insert(secondSourceBench)

        let active = WorkoutSession(
            title: "Today",
            startedAt: Date(timeIntervalSince1970: 200),
            status: .active,
            source: .pastWorkout,
            sourceSessionID: selectedSource.id
        )
        let deletedFirstActiveBench = LoggedExercise(
            orderIndex: 1,
            exercise: exercise,
            sourceLoggedExerciseID: firstSourceBench.id,
            deletedAt: Date(timeIntervalSince1970: 250)
        )
        deletedFirstActiveBench.sets.append(
            LoggedSet(orderIndex: 0, deletedAt: Date(timeIntervalSince1970: 250), sourceLoggedSetID: firstSourceSet.id)
        )
        let remainingSecondActiveBench = LoggedExercise(
            orderIndex: 0,
            exercise: exercise,
            sourceLoggedExerciseID: secondSourceBench.id
        )
        remainingSecondActiveBench.sets.append(LoggedSet(orderIndex: 0, sourceLoggedSetID: secondSourceSet.id))
        active.loggedExercises.append(contentsOf: [deletedFirstActiveBench, remainingSecondActiveBench])
        context.insert(active)
        context.insert(deletedFirstActiveBench)
        context.insert(remainingSecondActiveBench)
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let lookup = PreviousSetPerformance.lastCompletedSetsByExerciseID(
            for: active.sortedLoggedExercises,
            in: sessions,
            ownerTokenIdentifier: nil,
            sourceSessionID: active.sourceSessionID
        )

        XCTAssertEqual(lookup[remainingSecondActiveBench.id], [
            PreviousSetPerformance(weight: 195, reps: 3),
        ])
    }

    func testPastWorkoutLookupReturnsEmptyWhenSourceSessionIsMissingOrDeleted() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Bench Press",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .chest
        )
        context.insert(exercise)

        let deletedSource = WorkoutSession(
            title: "Deleted Source",
            startedAt: Date(timeIntervalSince1970: 100),
            status: .completed,
            source: .blank,
            deletedAt: Date(timeIntervalSince1970: 150)
        )
        let deletedSourceLogged = LoggedExercise(orderIndex: 0, exercise: exercise)
        deletedSourceLogged.sets.append(
            LoggedSet(orderIndex: 0, weight: 185, reps: 5, isCompleted: true, completedAt: deletedSource.startedAt)
        )
        deletedSource.loggedExercises.append(deletedSourceLogged)
        context.insert(deletedSource)
        context.insert(deletedSourceLogged)

        let missingSourceActive = WorkoutSession(
            title: "Missing Source Active",
            startedAt: Date(timeIntervalSince1970: 200),
            status: .active,
            source: .pastWorkout,
            sourceSessionID: UUID()
        )
        let missingSourceLogged = LoggedExercise(orderIndex: 0, exercise: exercise)
        missingSourceActive.loggedExercises.append(missingSourceLogged)
        context.insert(missingSourceActive)
        context.insert(missingSourceLogged)

        let deletedSourceActive = WorkoutSession(
            title: "Deleted Source Active",
            startedAt: Date(timeIntervalSince1970: 300),
            status: .active,
            source: .pastWorkout,
            sourceSessionID: deletedSource.id
        )
        let deletedSourceActiveLogged = LoggedExercise(
            orderIndex: 0,
            exercise: exercise,
            sourceLoggedExerciseID: deletedSourceLogged.id
        )
        deletedSourceActive.loggedExercises.append(deletedSourceActiveLogged)
        context.insert(deletedSourceActive)
        context.insert(deletedSourceActiveLogged)
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let missingLookup = PreviousSetPerformance.lastCompletedSetsByExerciseID(
            for: missingSourceActive.sortedLoggedExercises,
            in: sessions,
            ownerTokenIdentifier: nil,
            sourceSessionID: missingSourceActive.sourceSessionID
        )
        let deletedLookup = PreviousSetPerformance.lastCompletedSetsByExerciseID(
            for: deletedSourceActive.sortedLoggedExercises,
            in: sessions,
            ownerTokenIdentifier: nil,
            sourceSessionID: deletedSourceActive.sourceSessionID
        )

        XCTAssertEqual(missingLookup[missingSourceLogged.id], [])
        XCTAssertEqual(deletedLookup[deletedSourceActiveLogged.id], [])
    }

    func testUnavailableSourceUsesLatestHistoryForLinkedAndUnlinkedExercises() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(name: "Bench Press", category: .strength,
                                equipment: .barbell, primaryMuscleGroup: .chest)
        context.insert(exercise)
        let source = WorkoutSession(title: "Source", startedAt: Date(timeIntervalSince1970: 100),
                                    status: .completed, source: .blank)
        let sourceExercise = LoggedExercise(orderIndex: 0, exercise: exercise)
        let sourceSet = LoggedSet(orderIndex: 0, weight: 185, reps: 5, isCompleted: true)
        sourceExercise.sets.append(sourceSet)
        source.loggedExercises.append(sourceExercise)
        context.insert(source)
        let surviving = WorkoutSession(title: "Surviving history", startedAt: Date(timeIntervalSince1970: 200),
                                       status: .completed, source: .blank)
        let historyExercise = LoggedExercise(orderIndex: 0, exercise: exercise)
        historyExercise.sets.append(LoggedSet(orderIndex: 0, weight: 205, reps: 8, isCompleted: true))
        surviving.loggedExercises.append(historyExercise)
        context.insert(surviving)
        let active = WorkoutSession(title: "Repeated", startedAt: .now, status: .active, source: .pastWorkout,
                                    sourceSessionID: source.id)
        let linked = LoggedExercise(orderIndex: 0, exercise: exercise, sourceLoggedExerciseID: sourceExercise.id)
        linked.sets.append(LoggedSet(orderIndex: 0, sourceLoggedSetID: sourceSet.id))
        let unlinked = LoggedExercise(orderIndex: 1, exercise: exercise)
        unlinked.sets.append(LoggedSet(orderIndex: 0))
        active.loggedExercises.append(contentsOf: [linked, unlinked])
        context.insert(active)
        try context.save()

        for sourceIsDeleted in [false, true] {
            source.deletedAt = sourceIsDeleted ? Date(timeIntervalSince1970: 300) : nil
            let sessions = sourceIsDeleted ? [source, surviving, active] : [surviving, active]
            let lookup = PreviousSetPerformance.lastCompletedSetsByExerciseID(
                for: active.sortedLoggedExercises, in: sessions,
                ownerTokenIdentifier: nil, sourceSessionID: source.id
            )
            XCTAssertEqual(lookup[linked.id], [PreviousSetPerformance(weight: 205, reps: 8)],
                           "Source deleted: \(sourceIsDeleted)")
            XCTAssertEqual(lookup[unlinked.id], [PreviousSetPerformance(weight: 205, reps: 8)],
                           "Source deleted: \(sourceIsDeleted)")
        }
    }

    func testPastWorkoutLookupPreservesIncompleteSourceSetPositions() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = Exercise(
            name: "Back Squat",
            category: .strength,
            equipment: .barbell,
            primaryMuscleGroup: .quads
        )
        context.insert(exercise)

        let selectedSource = WorkoutSession(
            title: "Selected Past Workout",
            startedAt: Date(timeIntervalSince1970: 100),
            status: .completed,
            source: .blank
        )
        let sourceSquat = LoggedExercise(orderIndex: 0, exercise: exercise)
        let incompleteSourceSet = LoggedSet(
            orderIndex: 0,
            isCompleted: false
        )
        let completedSourceSet = LoggedSet(
            orderIndex: 1,
            weight: 225,
            reps: 5,
            isCompleted: true,
            completedAt: selectedSource.startedAt
        )
        sourceSquat.sets.append(contentsOf: [incompleteSourceSet, completedSourceSet])
        selectedSource.loggedExercises.append(sourceSquat)
        context.insert(selectedSource)
        context.insert(sourceSquat)

        let active = WorkoutSession(
            title: "Today",
            startedAt: Date(timeIntervalSince1970: 200),
            status: .active,
            source: .pastWorkout,
            sourceSessionID: selectedSource.id
        )
        let activeSquat = LoggedExercise(
            orderIndex: 0,
            exercise: exercise,
            sourceLoggedExerciseID: sourceSquat.id
        )
        activeSquat.sets.append(contentsOf: [
            LoggedSet(orderIndex: 0, sourceLoggedSetID: incompleteSourceSet.id),
            LoggedSet(orderIndex: 1, sourceLoggedSetID: completedSourceSet.id),
        ])
        active.loggedExercises.append(activeSquat)
        context.insert(active)
        context.insert(activeSquat)
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        let lookup = PreviousSetPerformance.lastCompletedSetsByExerciseID(
            for: active.sortedLoggedExercises,
            in: sessions,
            ownerTokenIdentifier: nil,
            sourceSessionID: active.sourceSessionID
        )

        XCTAssertEqual(lookup[activeSquat.id], [
            PreviousSetPerformance(weight: nil, reps: nil),
            PreviousSetPerformance(weight: 225, reps: 5),
        ])
    }

    func testDisplayTextIncludesRepsWhenWeightIsMissing() {
        let previous = PreviousSetPerformance(weight: nil, reps: 8)

        XCTAssertEqual(previous.displayText(weightUnit: .pounds), "- × 8")
    }

    func testCacheReloadPolicySkipsUpdatesConfinedToTheActiveWorkoutGraph() {
        let activeIDs: Set = [UUID(), UUID(), UUID()]

        XCTAssertFalse(
            PreviousSetsCacheReloadPolicy.shouldReload(
                insertedIDs: [],
                updatedIDs: [activeIDs.first!],
                deletedIDs: [],
                activeGraphIDs: activeIDs
            )
        )
    }

    func testCacheReloadPolicyReloadsForStructuralOrExternalChanges() {
        let activeID = UUID()
        let externalID = UUID()

        XCTAssertTrue(
            PreviousSetsCacheReloadPolicy.shouldReload(
                insertedIDs: [activeID],
                updatedIDs: [],
                deletedIDs: [],
                activeGraphIDs: [activeID]
            )
        )
        XCTAssertTrue(
            PreviousSetsCacheReloadPolicy.shouldReload(
                insertedIDs: [],
                updatedIDs: [externalID],
                deletedIDs: [],
                activeGraphIDs: [activeID]
            )
        )
        XCTAssertTrue(
            PreviousSetsCacheReloadPolicy.shouldReload(
                insertedIDs: [],
                updatedIDs: [],
                deletedIDs: [activeID],
                activeGraphIDs: [activeID]
            )
        )
        XCTAssertTrue(
            PreviousSetsCacheReloadPolicy.shouldReload(
                insertedIDs: [],
                updatedIDs: [activeID],
                deletedIDs: [],
                activeGraphIDs: [activeID],
                activeStructureChanged: true
            )
        )
        XCTAssertTrue(
            PreviousSetsCacheReloadPolicy.shouldReload(
                insertedIDs: [],
                updatedIDs: [],
                deletedIDs: [],
                activeGraphIDs: [activeID],
                invalidatedAllIdentifiers: true
            )
        )
    }

    /// The store-backed lookup must give the same answer as reading every workout, on random
    /// histories with ties, tombstones, renamed and unlinked exercises, other owners, missing
    /// sources and unsaved edits.
    func testStoreLookupMatchesReadingEveryWorkout() throws {
        var seen: [String: Int] = [:]
        for seed in 0..<40 {
            var random = SeededGenerator(state: UInt64(seed))
            func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &random) < percent }
            let owners: [String?] = ["issuer|a", "issuer|b", nil]
            let container = try SwiftDataTestSupport.makeInMemoryContainer()
            let context = ModelContext(container)
            context.autosaveEnabled = false
            // Two everyday exercises and four that turn up rarely.
            let exercises = (0..<6).map {
                Exercise(name: "Exercise \($0 % 4)", category: .strength, equipment: $0 % 2 == 0 ? .barbell : .dumbbell,
                         primaryMuscleGroup: .chest, trackingMethod: $0 == 3 ? .duration : .reps)
            }
            exercises.forEach(context.insert)

            func log(_ exercise: Exercise, at index: Int, in session: WorkoutSession) {
                let logged = LoggedExercise(
                    orderIndex: index, exercise: chance(15) ? nil : exercise,
                    exerciseSnapshotName: chance(30) ? exercise.name.uppercased() : exercise.name,
                    exerciseSnapshotEquipmentRaw: exercise.equipmentRaw, trackingMethod: exercise.trackingMethod
                )
                context.insert(logged)
                logged.session = session
                for setIndex in 0..<Int.random(in: 0...3, using: &random) {
                    let set = LoggedSet(
                        orderIndex: setIndex, weight: Double(Int.random(in: 1...500, using: &random)),
                        reps: Int.random(in: 1...20, using: &random), durationSeconds: Int.random(in: 1...90, using: &random),
                        isCompleted: chance(75)
                    )
                    context.insert(set)
                    set.loggedExercise = logged
                    if chance(10) { set.deletedAt = .now }
                }
                if chance(10) { logged.deletedAt = .now }
            }

            let base = Date(timeIntervalSince1970: 1_700_000_000)
            var history: [WorkoutSession] = []
            for index in 0..<Int.random(in: 0...45, using: &random) {
                let day = Double(Int.random(in: 0..<60, using: &random)) * 86_400
                let session = WorkoutSession(
                    title: ["A", "b", "É"].randomElement(using: &random)!,
                    startedAt: chance(30) ? history.last?.startedAt ?? base : base.addingTimeInterval(day),
                    status: chance(85) ? .completed : .discarded, source: .blank,
                    syncOwnerTokenIdentifier: owners.randomElement(using: &random)!
                )
                context.insert(session)
                for position in 0..<2 {
                    let isRare = index % 11 == 0
                    log(exercises[Int.random(in: isRare ? 2..<6 : 0..<2, using: &random)], at: position, in: session)
                }
                if chance(10) { session.deletedAt = .now }
                history.append(session)
            }

            let active = WorkoutSession(title: "Now", startedAt: base.addingTimeInterval(86_400 * 90), status: .active, source: .blank)
            context.insert(active)
            if let source = history.randomElement(using: &random), chance(60) {
                active.source = .pastWorkout
                active.sourceSessionID = chance(85) ? source.id : UUID()
                for old in source.sortedLoggedExercises {
                    let logged = LoggedExercise(
                        orderIndex: old.orderIndex, exercise: old.exercise, exerciseSnapshotName: old.exerciseSnapshotName,
                        exerciseSnapshotEquipmentRaw: old.exerciseSnapshotEquipmentRaw, trackingMethod: old.trackingMethod,
                        sourceLoggedExerciseID: old.id
                    )
                    context.insert(logged)
                    logged.session = active
                    for oldSet in old.sortedSets {
                        let set = LoggedSet(orderIndex: oldSet.orderIndex, sourceLoggedSetID: chance(85) ? oldSet.id : nil)
                        context.insert(set)
                        set.loggedExercise = logged
                    }
                }
            }
            for (offset, exercise) in exercises.enumerated() { log(exercise, at: 10 + offset, in: active) }
            try context.save()

            func check(_ context: ModelContext, _ phase: String) throws {
                let sessions = try context.fetch(FetchDescriptor<WorkoutSession>())
                let active = try XCTUnwrap(sessions.first { $0.status == .active })
                for owner in owners {
                    let expected = PreviousSetPerformance.lastCompletedSetsByExerciseID(
                        for: active.sortedLoggedExercises, in: sessions, ownerTokenIdentifier: owner,
                        sourceSessionID: active.source == .pastWorkout ? active.sourceSessionID : nil
                    )
                    let result = try PreviousSetPerformance.lastCompletedSetsByExerciseID(
                        in: active, ownerTokenIdentifier: owner, context: context
                    )
                    XCTAssertEqual(result, expected, "seed \(seed), \(phase), owner \(owner ?? "none")")
                    for logged in active.sortedLoggedExercises {
                        let kind = logged.exercise == nil ? "unlinked" : logged.sourceLoggedExerciseID == nil ? "linked" : "copied"
                        seen["\(kind) \(expected[logged.id]?.isEmpty == false ? "found" : "empty")", default: 0] += 1
                    }
                }
            }
            try check(context, "saved")
            try check(ModelContext(container), "new context")

            for session in history where chance(20) {
                switch Int.random(in: 0..<6, using: &random) {
                case 0: session.deletedAt = session.deletedAt == nil ? .now : nil
                case 1: session.startedAt = base.addingTimeInterval(86_400 * 80)
                case 2: session.loggedExercises.first?.deletedAt = .now
                case 3: session.loggedExercises.first?.exercise = exercises.randomElement(using: &random)
                case 4: session.loggedExercises.first?.sets.first?.isCompleted.toggle()
                default: session.status = session.status == .completed ? .discarded : .completed
                }
                if chance(40) { try check(context, "unsaved edits") }
            }
            try check(context, "all unsaved edits")
        }
        for kind in ["linked", "copied", "unlinked"] {
            XCTAssertGreaterThan(seen["\(kind) found"] ?? 0, 0, kind)
            XCTAssertGreaterThan(seen["\(kind) empty"] ?? 0, 0, kind)
        }
    }

    /// Workouts that started together rank by title. The winner can sit past the end of a
    /// limited fetch, for both the recent workouts and the search by exercise.
    func testStoreLookupBreaksStartDateTiesByTitleAcrossFetchLimits() throws {
        for newerWorkouts in [0, 20] {
            let container = try SwiftDataTestSupport.makeInMemoryContainer()
            let context = container.mainContext
            let bench = Exercise(name: "Bench Press", category: .strength, equipment: .barbell, primaryMuscleGroup: .chest)
            let squat = Exercise(name: "Back Squat", category: .strength, equipment: .barbell, primaryMuscleGroup: .quads)
            context.insert(bench)
            context.insert(squat)
            for index in 0..<30 {
                try insertCompletedSession(startedAt: Date(timeIntervalSince1970: 100), exercise: bench,
                                           sets: [(Double(index), 5)], in: context)
            }
            for (index, session) in try context.fetch(FetchDescriptor<WorkoutSession>()).enumerated() {
                // The winner is in the middle, so no fetch order puts it in a short page.
                session.title = String(format: "%02d", (index + 15) % 30)
            }
            for index in 0..<newerWorkouts {
                try insertCompletedSession(startedAt: Date(timeIntervalSince1970: Double(200 + index)), exercise: squat,
                                           sets: [(225, 5)], in: context)
            }
            let first = try XCTUnwrap(try context.fetch(FetchDescriptor<WorkoutSession>()).first { $0.title == "00" })
            let active = WorkoutSession(title: "Now", startedAt: Date(timeIntervalSince1970: 900), status: .active, source: .blank)
            let logged = LoggedExercise(orderIndex: 0, exercise: bench)
            active.loggedExercises.append(logged)
            context.insert(active)
            try context.save()

            let lookup = try PreviousSetPerformance.lastCompletedSetsByExerciseID(
                in: active, ownerTokenIdentifier: nil, context: context
            )
            XCTAssertEqual(lookup[logged.id]?.first?.weight, first.sortedLoggedExercises.first?.sortedSets.first?.weight)
        }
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

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
