import Foundation
import SwiftData
import XCTest
@testable import BarosCore

@MainActor
final class UnfinishedSyncWorkTests: XCTestCase {
    private let owner = "issuer|owner_a"
    private let otherOwner = "issuer|owner_b"

    func testOwnerlessEntriesCountOnlyWhenTheOwnerCanClaimThem() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let ownersWork = try seedMixedStore(in: context)

        let work = UnfinishedSyncWork(
            ownerTokenIdentifier: owner,
            among: try context.fetch(FetchDescriptor<SyncOutboxEntry>()),
            context: context
        )

        XCTAssertEqual(Set(work.entries.map(\.id)), ownersWork)
    }

    func testOwnerlessWorkSyncNeverSendsLeavesSyncStatusUpToDate() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let otherOwnersExercise = Exercise(
            name: "Other owner press",
            category: .strength,
            equipment: .barbell,
            primaryMuscle: "Chest",
            syncOwnerTokenIdentifier: otherOwner
        )
        context.insert(otherOwnersExercise)
        for status in [SyncOutboxStatus.pending, .failed, .blocked] {
            context.insert(SyncOutboxEntry(
                entityKind: .exercise,
                entityID: status == .pending ? otherOwnersExercise.id : UUID(),
                operation: .update,
                status: status,
                ownerTokenIdentifier: nil,
                createdAt: Date(timeIntervalSince1970: 100),
                updatedAt: Date(timeIntervalSince1970: 100)
            ))
        }
        try context.save()

        let state = SyncStatusDisplayState.make(
            ownerTokenIdentifier: owner,
            isSyncing: false,
            lastSyncedAt: Date(timeIntervalSince1970: 940),
            lastFailureMessage: nil,
            unfinishedWork: UnfinishedSyncWork(
                ownerTokenIdentifier: owner,
                among: try context.fetch(FetchDescriptor<SyncOutboxEntry>()),
                context: context
            ),
            now: Date(timeIntervalSince1970: 1_000)
        )

        XCTAssertEqual(state.kind, .upToDate)
        XCTAssertEqual(state.subtitle, "Last synced 1 min ago.")
        XCTAssertFalse(state.showsGlobalFailureNotice)
    }

    func testNoCurrentOwnerHasNoUnfinishedSyncWork() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        try seedMixedStore(in: context)

        let work = UnfinishedSyncWork(
            ownerTokenIdentifier: nil,
            among: try context.fetch(FetchDescriptor<SyncOutboxEntry>()),
            context: context
        )

        XCTAssertTrue(work.isEmpty)
    }

    func testUnfinishedSyncWorkIsWhatPrepareForSyncLeavesTheOwnerToSend() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        try seedMixedStore(in: context)
        let work = UnfinishedSyncWork(ownerTokenIdentifier: owner, context: context)
        let storedEntryIDs = Set(try context.fetch(FetchDescriptor<SyncOutboxEntry>()).map(\.id))

        try SyncCoordinator(client: FakeSyncClient()).prepareForSync(ownerTokenIdentifier: owner, context: context)

        let ownersEntryIDs = try context.fetch(FetchDescriptor<SyncOutboxEntry>())
            .filter { storedEntryIDs.contains($0.id) && $0.isActive && $0.ownerTokenIdentifier == owner }
            .map(\.id)
        XCTAssertEqual(Set(work.entries.map(\.id)), Set(ownersEntryIDs))
    }

    /// One outbox entry of each ownership case. Returns the IDs of the entries
    /// that are the owner's Unfinished Sync Work.
    @discardableResult
    private func seedMixedStore(in context: ModelContext) throws -> Set<UUID> {
        var ownersWork = Set<UUID>()
        func insertEntry(
            _ entityKind: SyncEntityKind,
            _ entityID: UUID,
            owner entryOwner: String? = nil,
            countsForOwner: Bool
        ) {
            let entry = SyncOutboxEntry(
                entityKind: entityKind,
                entityID: entityID,
                operation: .update,
                ownerTokenIdentifier: entryOwner,
                now: Date(timeIntervalSince1970: 100)
            )
            context.insert(entry)
            if countsForOwner {
                ownersWork.insert(entry.id)
            }
        }
        func exercise(_ name: String, owner exerciseOwner: String?) -> Exercise {
            let exercise = Exercise(
                name: name,
                category: .strength,
                equipment: .barbell,
                primaryMuscle: "Chest",
                syncOwnerTokenIdentifier: exerciseOwner
            )
            context.insert(exercise)
            return exercise
        }
        func completedWorkout(owner workoutOwner: String?) -> LoggedSet {
            let set = LoggedSet(orderIndex: 0, weight: 185, reps: 5, isCompleted: true)
            context.insert(WorkoutSession(
                title: "Push Day",
                startedAt: Date(timeIntervalSince1970: 50),
                status: .completed,
                source: .blank,
                syncOwnerTokenIdentifier: workoutOwner,
                loggedExercises: [LoggedExercise(orderIndex: 0, sets: [set])]
            ))
            return set
        }

        insertEntry(.exercise, exercise("Owner press", owner: owner).id, owner: owner, countsForOwner: true)
        insertEntry(.exercise, exercise("Other owner squat", owner: otherOwner).id, owner: otherOwner, countsForOwner: false)
        insertEntry(.exercise, exercise("Unclaimed row", owner: nil).id, countsForOwner: true)
        insertEntry(.loggedSet, completedWorkout(owner: nil).id, countsForOwner: true)
        insertEntry(.exercise, exercise("Other owner curl", owner: otherOwner).id, countsForOwner: false)
        insertEntry(.loggedSet, completedWorkout(owner: otherOwner).id, countsForOwner: false)
        insertEntry(.workoutTemplate, UUID(), countsForOwner: false)
        try context.save()
        return ownersWork
    }
}
