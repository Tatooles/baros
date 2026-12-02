import XCTest
@testable import BarosCore

final class WorkoutExerciseCollapseStateTests: XCTestCase {
    func testCompletedExerciseStaysOpenUntilMovingToAnotherExercise() {
        let first = UUID()
        let second = UUID()
        var state = WorkoutExerciseCollapseState()
        let items = [
            WorkoutExerciseCollapseItem(id: first, isComplete: true),
            WorkoutExerciseCollapseItem(id: second, isComplete: false),
        ]

        XCTAssertTrue(state.handleInteraction(with: first, exercises: items).isEmpty)
        XCTAssertFalse(state.isCollapsed(first))

        let collapsed = state.handleInteraction(with: second, exercises: items)
        XCTAssertEqual(collapsed, [first])
        XCTAssertTrue(state.isCollapsed(first))
        XCTAssertFalse(state.isCollapsed(second))
    }

    func testIncompleteExerciseDoesNotAutoCollapseWhenMovingAway() {
        let first = UUID()
        let second = UUID()
        var state = WorkoutExerciseCollapseState()
        let items = [
            WorkoutExerciseCollapseItem(id: first, isComplete: false),
            WorkoutExerciseCollapseItem(id: second, isComplete: false),
        ]

        XCTAssertTrue(state.handleInteraction(with: second, exercises: items).isEmpty)
        XCTAssertFalse(state.isCollapsed(first))
    }

    func testSupersetWaitsUntilAllMembersCompleteThenCollapsesTogether() {
        let group = UUID()
        let first = UUID()
        let second = UUID()
        let third = UUID()
        var state = WorkoutExerciseCollapseState()

        let partialSuperset = [
            WorkoutExerciseCollapseItem(id: first, supersetGroupID: group, isComplete: true),
            WorkoutExerciseCollapseItem(id: second, supersetGroupID: group, isComplete: false),
            WorkoutExerciseCollapseItem(id: third, isComplete: false),
        ]
        XCTAssertTrue(state.handleInteraction(with: second, exercises: partialSuperset).isEmpty)
        XCTAssertTrue(state.handleInteraction(with: third, exercises: partialSuperset).isEmpty)
        XCTAssertFalse(state.isCollapsed(first))
        XCTAssertFalse(state.isCollapsed(second))

        let completeSuperset = [
            WorkoutExerciseCollapseItem(id: first, supersetGroupID: group, isComplete: true),
            WorkoutExerciseCollapseItem(id: second, supersetGroupID: group, isComplete: true),
            WorkoutExerciseCollapseItem(id: third, isComplete: false),
        ]
        XCTAssertTrue(state.handleInteraction(with: first, exercises: completeSuperset).isEmpty)
        XCTAssertTrue(state.handleInteraction(with: second, exercises: completeSuperset).isEmpty)
        XCTAssertFalse(state.isCollapsed(first))
        XCTAssertFalse(state.isCollapsed(second))

        let collapsed = state.handleInteraction(with: third, exercises: completeSuperset)
        XCTAssertEqual(collapsed, [first, second])
        XCTAssertTrue(state.isCollapsed(first))
        XCTAssertTrue(state.isCollapsed(second))
        XCTAssertFalse(state.isCollapsed(third))
    }

    func testManualReExpandKeepsCompletedExerciseOpenUntilItBecomesIncompleteAndFinishesAgain() {
        let first = UUID()
        let second = UUID()
        var state = WorkoutExerciseCollapseState()
        let completeFirst = [
            WorkoutExerciseCollapseItem(id: first, isComplete: true),
            WorkoutExerciseCollapseItem(id: second, isComplete: false),
        ]

        state.handleInteraction(with: second, exercises: completeFirst)
        XCTAssertTrue(state.isCollapsed(first))

        XCTAssertTrue(state.setManualCollapsed(false, for: first, exercises: completeFirst).isEmpty)
        XCTAssertFalse(state.isCollapsed(first))

        // Moving back to second respects the user's manual re-expand.
        XCTAssertTrue(state.handleInteraction(with: second, exercises: completeFirst).isEmpty)
        XCTAssertFalse(state.isCollapsed(first))

        // Adding or unchecking a set makes first incomplete, resetting suppression.
        let incompleteFirst = [
            WorkoutExerciseCollapseItem(id: first, isComplete: false),
            WorkoutExerciseCollapseItem(id: second, isComplete: false),
        ]
        state.handleInteraction(with: first, exercises: incompleteFirst)

        // Finishing first again and moving away auto-collapses it again.
        XCTAssertEqual(state.handleInteraction(with: second, exercises: completeFirst), [first])
        XCTAssertTrue(state.isCollapsed(first))
    }

    func testManualExpandOfIncompleteExerciseDoesNotSuppressLaterAutoCollapse() {
        let first = UUID()
        let second = UUID()
        var state = WorkoutExerciseCollapseState()
        let incomplete = [
            WorkoutExerciseCollapseItem(id: first, isComplete: false),
            WorkoutExerciseCollapseItem(id: second, isComplete: false),
        ]

        state.setManualCollapsed(true, for: first, exercises: incomplete)
        state.setManualCollapsed(false, for: first, exercises: incomplete)
        XCTAssertFalse(state.isCollapsed(first))

        let completeFirst = [
            WorkoutExerciseCollapseItem(id: first, isComplete: true),
            WorkoutExerciseCollapseItem(id: second, isComplete: false),
        ]
        XCTAssertEqual(state.handleInteraction(with: second, exercises: completeFirst), [first])
        XCTAssertTrue(state.isCollapsed(first))
    }

    func testManualExpandOfAnotherExerciseAutoCollapsesCompletedExerciseButManualCollapseDoesNot() {
        let first = UUID()
        let second = UUID()
        var state = WorkoutExerciseCollapseState()
        let items = [
            WorkoutExerciseCollapseItem(id: first, isComplete: true),
            WorkoutExerciseCollapseItem(id: second, isComplete: false),
        ]

        XCTAssertTrue(state.setManualCollapsed(true, for: second, exercises: items).isEmpty)
        XCTAssertFalse(state.isCollapsed(first))
        XCTAssertTrue(state.isCollapsed(second))

        XCTAssertEqual(state.setManualCollapsed(false, for: second, exercises: items), [first])
        XCTAssertTrue(state.isCollapsed(first))
        XCTAssertFalse(state.isCollapsed(second))
    }

    func testReExpandingOneSupersetMemberLeavesPartnerCollapsedAndKeepsMemberOpen() {
        let group = UUID()
        let first = UUID()
        let second = UUID()
        let third = UUID()
        var state = WorkoutExerciseCollapseState()
        let items = [
            WorkoutExerciseCollapseItem(id: first, supersetGroupID: group, isComplete: true),
            WorkoutExerciseCollapseItem(id: second, supersetGroupID: group, isComplete: true),
            WorkoutExerciseCollapseItem(id: third, isComplete: false),
        ]

        state.handleInteraction(with: third, exercises: items)
        XCTAssertTrue(state.isCollapsed(first))
        XCTAssertTrue(state.isCollapsed(second))

        state.setManualCollapsed(false, for: first, exercises: items)
        XCTAssertFalse(state.isCollapsed(first))
        XCTAssertTrue(state.isCollapsed(second))

        XCTAssertTrue(state.handleInteraction(with: third, exercises: items).isEmpty)
        XCTAssertFalse(state.isCollapsed(first))
        XCTAssertTrue(state.isCollapsed(second))
    }

    func testReconcilePrunesRemovedExercises() {
        let removed = UUID()
        let remaining = UUID()
        var state = WorkoutExerciseCollapseState()
        let initial = [
            WorkoutExerciseCollapseItem(id: removed, isComplete: true),
            WorkoutExerciseCollapseItem(id: remaining, isComplete: false),
        ]

        state.handleInteraction(with: remaining, exercises: initial)
        XCTAssertTrue(state.isCollapsed(removed))

        state.reconcile(with: [WorkoutExerciseCollapseItem(id: remaining, isComplete: false)])
        XCTAssertFalse(state.isCollapsed(removed))
        XCTAssertTrue(state.collapsedExerciseIDs.isEmpty)
    }

    func testLoggedExerciseItemRequiresAtLeastOneActiveCompletedSet() {
        let empty = LoggedExercise(orderIndex: 0, exerciseSnapshotName: "Bench Press", sets: [])
        XCTAssertFalse(WorkoutExerciseCollapseItem(empty).isComplete)

        let deletedOnly = LoggedExercise(
            orderIndex: 1,
            exerciseSnapshotName: "Squat",
            sets: [LoggedSet(orderIndex: 0, isCompleted: true, deletedAt: .now)]
        )
        XCTAssertFalse(WorkoutExerciseCollapseItem(deletedOnly).isComplete)

        let partial = LoggedExercise(
            orderIndex: 2,
            exerciseSnapshotName: "Row",
            sets: [
                LoggedSet(orderIndex: 0, isCompleted: true),
                LoggedSet(orderIndex: 1, isCompleted: false),
            ]
        )
        XCTAssertFalse(WorkoutExerciseCollapseItem(partial).isComplete)

        let completeWithDeletedIncomplete = LoggedExercise(
            orderIndex: 3,
            exerciseSnapshotName: "Press",
            sets: [
                LoggedSet(orderIndex: 0, isCompleted: true),
                LoggedSet(orderIndex: 1, isCompleted: false, deletedAt: .now),
            ]
        )
        XCTAssertTrue(WorkoutExerciseCollapseItem(completeWithDeletedIncomplete).isComplete)
    }

    func testContainsCollapsedExerciseAboveOnlyMatchesEarlierExercises() {
        let first = UUID()
        let second = UUID()
        let third = UUID()
        let items = [
            WorkoutExerciseCollapseItem(id: first, isComplete: true),
            WorkoutExerciseCollapseItem(id: second, isComplete: false),
            WorkoutExerciseCollapseItem(id: third, isComplete: true),
        ]

        XCTAssertTrue(
            WorkoutExerciseCollapseState.containsCollapsedExerciseAbove(
                second,
                in: [first],
                exercises: items
            )
        )
        XCTAssertFalse(
            WorkoutExerciseCollapseState.containsCollapsedExerciseAbove(
                second,
                in: [third],
                exercises: items
            )
        )
        XCTAssertFalse(
            WorkoutExerciseCollapseState.containsCollapsedExerciseAbove(
                second,
                in: [],
                exercises: items
            )
        )
    }
}
