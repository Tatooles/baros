import Foundation
import SwiftData
import XCTest
@testable import BarosCore

@MainActor
final class SwiftDataAppleHealthSnapshotSourceTests: XCTestCase {
    private let owner = "issuer|owner"
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeSource(
        _ container: ModelContainer,
        _ visibility: SwiftDataAppleHealthSnapshotSource.CurrentOwnerVisibility
    ) -> SwiftDataAppleHealthSnapshotSource {
        SwiftDataAppleHealthSnapshotSource(container: container, currentOwner: { visibility })
    }

    func testReadsSavedActiveWorkoutsAndRequestedOnesOnly() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let active = WorkoutSession(title: "Push", startedAt: start, status: .active, source: .blank, syncOwnerTokenIdentifier: owner)
        let tracked = WorkoutSession(title: "Pull", startedAt: start, endedAt: start.addingTimeInterval(3_000), status: .completed, source: .blank)
        let untracked = WorkoutSession(title: "Legs", startedAt: start, endedAt: start.addingTimeInterval(3_000), status: .completed, source: .blank)
        [active, tracked, untracked].forEach(context.insert)
        try context.save()

        let snapshots = try makeSource(container, .resolved(ownerTokenIdentifier: owner))
            .snapshots(includingWorkoutIDs: [tracked.id])

        XCTAssertEqual(Set(snapshots.map(\.workoutID)), [active.id, tracked.id])
        let activeSnapshot = try XCTUnwrap(snapshots.first { $0.workoutID == active.id })
        XCTAssertEqual(activeSnapshot.status, .active)
        XCTAssertTrue(activeSnapshot.isVisible)
        let completed = try XCTUnwrap(snapshots.first { $0.workoutID == tracked.id })
        XCTAssertEqual(completed.status, .completed)
        XCTAssertEqual(completed.endedAt, start.addingTimeInterval(3_000))
    }

    func testUnsavedChangesAreNotSeen() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let session = WorkoutSession(title: "Push", startedAt: start, status: .active, source: .blank, syncOwnerTokenIdentifier: owner)
        context.insert(session)
        try context.save()

        session.status = .completed
        session.endedAt = start.addingTimeInterval(60)

        let snapshot = try XCTUnwrap(makeSource(container, .resolved(ownerTokenIdentifier: owner))
            .snapshots(includingWorkoutIDs: [session.id]).first)
        XCTAssertEqual(snapshot.status, .active, "Only committed state counts")
    }

    func testActiveWorkoutOfAnotherOwnerIsHidden() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let session = WorkoutSession(title: "Push", startedAt: start, status: .active, source: .blank, syncOwnerTokenIdentifier: owner)
        container.mainContext.insert(session)
        try container.mainContext.save()

        let snapshot = try XCTUnwrap(makeSource(container, .resolved(ownerTokenIdentifier: nil))
            .snapshots(includingWorkoutIDs: []).first)

        XCTAssertFalse(snapshot.isVisible)
    }

    func testTombstoneIsReportedAsDeleted() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let session = WorkoutSession(
            title: "Pull", startedAt: start, endedAt: start.addingTimeInterval(60), status: .completed,
            source: .blank, deletedAt: start.addingTimeInterval(120)
        )
        container.mainContext.insert(session)
        try container.mainContext.save()

        let snapshot = try XCTUnwrap(makeSource(container, .resolved(ownerTokenIdentifier: nil))
            .snapshots(includingWorkoutIDs: [session.id]).first)

        XCTAssertTrue(snapshot.isDeleted)
    }

    func testUnknownStatusIsDiscardedAndReadOnlyWhenRequested() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let tracked = WorkoutSession(title: "Pull", startedAt: start, status: .completed, source: .blank)
        let untracked = WorkoutSession(title: "Legs", startedAt: start, status: .completed, source: .blank)
        [tracked, untracked].forEach {
            container.mainContext.insert($0)
            $0.statusRaw = "paused-by-a-later-build"
        }
        try container.mainContext.save()

        let snapshots = try makeSource(container, .resolved(ownerTokenIdentifier: nil))
            .snapshots(includingWorkoutIDs: [tracked.id])

        XCTAssertEqual(snapshots.map(\.workoutID), [tracked.id])
        XCTAssertEqual(snapshots.first?.status, .discarded)
    }

    func testDeletedActiveWorkoutIsReadWithoutBeingRequested() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let session = WorkoutSession(
            title: "Push", startedAt: start, status: .active, source: .blank, deletedAt: start.addingTimeInterval(120)
        )
        container.mainContext.insert(session)
        try container.mainContext.save()

        let snapshot = try XCTUnwrap(makeSource(container, .resolved(ownerTokenIdentifier: nil))
            .snapshots(includingWorkoutIDs: []).first)

        XCTAssertEqual(snapshot.workoutID, session.id)
        XCTAssertTrue(snapshot.isDeleted)
        XCTAssertFalse(snapshot.isVisible)
    }

    /// The Health ledger never drops a saved workout, so the request grows for as long as the app is used.
    /// SQLite's default limit is 32,766 variables in one statement.
    func testRequestLargerThanSQLitesDefaultVariableLimit() throws {
        let storeURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).store")
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: storeURL.path + suffix)
            }
        }
        let container = try SwiftDataTestSupport.makeDiskBackedContainer(storeURL: storeURL)
        let tracked = WorkoutSession(title: "Pull", startedAt: start, status: .completed, source: .blank)
        let untracked = WorkoutSession(title: "Legs", startedAt: start, status: .completed, source: .blank)
        [tracked, untracked].forEach(container.mainContext.insert)
        try container.mainContext.save()
        let missingIDs = (0..<40_000).map { _ in UUID() }

        let snapshots = try makeSource(container, .resolved(ownerTokenIdentifier: nil))
            .snapshots(includingWorkoutIDs: Set(missingIDs + [tracked.id]))

        XCTAssertEqual(snapshots.map(\.workoutID), [tracked.id], "An ID without a row is missing, not an error")
    }

    func testUnresolvedOwnerIsUnknownNotMissing() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()

        XCTAssertThrowsError(try makeSource(container, .unresolved).snapshots(includingWorkoutIDs: []))
    }

    func testLocalDataResetTellsTheObserverBeforeRowsGoAndAfterward() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        context.insert(WorkoutSession(title: "Push", startedAt: start, status: .active, source: .blank))
        try context.save()
        let observer = ResetObserverSpy(container: container)

        try LocalDataResetService(observer: observer).reset(context: context)

        XCTAssertEqual(observer.events, ["willBegin(rows: 1)", "didEnd(rows: 0, succeeded: true)"])
    }
}

@MainActor
private final class ResetObserverSpy: LocalDataResetObserving {
    let container: ModelContainer
    var events: [String] = []

    init(container: ModelContainer) {
        self.container = container
    }

    private var rowCount: Int {
        (try? ModelContext(container).fetchCount(FetchDescriptor<WorkoutSession>())) ?? -1
    }

    func localDataResetWillBegin() {
        events.append("willBegin(rows: \(rowCount))")
    }

    func localDataResetDidEnd(succeeded: Bool) {
        events.append("didEnd(rows: \(rowCount), succeeded: \(succeeded))")
    }
}
