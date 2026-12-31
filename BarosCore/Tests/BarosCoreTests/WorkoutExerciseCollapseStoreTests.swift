import SwiftData
import XCTest
@testable import BarosCore

@MainActor
final class WorkoutExerciseCollapseStoreTests: XCTestCase {
    private enum Failure: Error { case injected }

    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "WorkoutExerciseCollapseStoreTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testRestoresCollapsedExercisesAndKeepsReopenedFinishedOnesOpen() {
        let reopened = UUID()
        let collapsedByHand = UUID()
        let current = UUID()
        let sessionID = UUID()
        let items = [
            WorkoutExerciseCollapseItem(id: reopened, isComplete: true),
            WorkoutExerciseCollapseItem(id: collapsedByHand, isComplete: false),
            WorkoutExerciseCollapseItem(id: current, isComplete: false),
        ]
        var state = WorkoutExerciseCollapseState()
        state.collapse(collapsedByHand)
        state.expand(reopened, exercises: items)
        WorkoutExerciseCollapseStore(defaults: defaults).save(state, for: sessionID)

        var restored = WorkoutExerciseCollapseStore(defaults: defaults).state(for: sessionID)

        XCTAssertTrue(restored.isCollapsed(collapsedByHand))
        XCTAssertTrue(restored.handleInteraction(with: current, exercises: items).isEmpty)
        XCTAssertFalse(restored.isCollapsed(reopened))
    }

    func testAnotherWorkoutStartsExpandedAndDoesNotClearTheSavedOne() {
        let store = WorkoutExerciseCollapseStore(defaults: defaults)
        let sessionID = UUID()
        let state = collapsedState()
        store.save(state, for: sessionID)

        XCTAssertEqual(store.state(for: UUID()), WorkoutExerciseCollapseState())
        store.save(WorkoutExerciseCollapseState(), for: UUID())
        store.clear(sessionID: UUID())
        XCTAssertEqual(store.state(for: sessionID), state)
    }

    func testUnreadableRecordStartsExpanded() {
        defaults.set(Data("not json".utf8), forKey: WorkoutExerciseCollapseStore.standardKey)

        XCTAssertEqual(
            WorkoutExerciseCollapseStore(defaults: defaults).state(for: UUID()),
            WorkoutExerciseCollapseState()
        )
    }

    func testFinishAndDiscardClearTheRecordOnlyOnceSaved() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let store = WorkoutExerciseCollapseStore(defaults: defaults)
        let engine = ActiveWorkoutEngine(exerciseCollapseStore: store)
        let state = collapsedState()
        let endings: [(WorkoutSession, (ModelContext) throws -> Void) throws -> Void] = [
            { try engine.finishWorkout($0, context: context, save: $1) },
            { try engine.discardWorkout($0, context: context, save: $1) },
        ]

        for end in endings {
            let session = try engine.startBlankWorkout(context: context)
            store.save(state, for: session.id)

            XCTAssertThrowsError(try end(session) { _ in throw Failure.injected })
            XCTAssertEqual(store.state(for: session.id), state)

            try end(session) { try $0.save() }
            XCTAssertNil(defaults.data(forKey: WorkoutExerciseCollapseStore.standardKey))
        }
    }

    func testLocalDataResetClearsTheRecord() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let store = WorkoutExerciseCollapseStore(defaults: defaults)
        store.save(collapsedState(), for: UUID())

        try LocalDataResetService(exerciseCollapseStore: store).reset(context: context)

        XCTAssertNil(defaults.data(forKey: WorkoutExerciseCollapseStore.standardKey))
    }

    private func collapsedState() -> WorkoutExerciseCollapseState {
        var state = WorkoutExerciseCollapseState()
        state.collapse(UUID())
        return state
    }
}
