import SwiftData
import XCTest
@testable import BarosCore

@MainActor
final class SyncOutboxCountsTests: XCTestCase {
    private let ownerA = "issuer|owner_a"

    /// Every status, kind and owner, including values this build doesn't know,
    /// must count as it did when Settings filtered the loaded entries.
    func testCountsMatchTheLoadedEntriesForEveryStatusKindAndOwner() throws {
        let context = ModelContext(try SwiftDataTestSupport.makeInMemoryContainer())
        let statuses = SyncOutboxStatus.allCases.map(\.rawValue) + ["paused", "Failed", ""]
        let kinds = SyncEntityKind.allCases.map(\.rawValue) + ["unknownTable", ""]
        for (index, statusRaw) in statuses.enumerated() {
            for kindRaw in kinds {
                for owner in [ownerA, "issuer|owner_b", nil] {
                    // A different number for each status, so a swapped one shows.
                    for _ in 0...index {
                        insertEntry(status: statusRaw, kind: kindRaw, owner: owner, into: context)
                    }
                }
            }
        }

        for _ in ["unsaved", "saved"] {
            for owner in [ownerA, "issuer|owner_b", "issuer|owner_c"] {
                let counts = SyncOutboxCounts.fetch(ownerTokenIdentifier: owner, context: context)
                let loaded = try loadedEntries(owner: owner, context: context)
                XCTAssertGreaterThan(counts.waiting, 0)
                XCTAssertEqual(counts.waiting, loaded.filter { $0.status == .pending || $0.status == .inFlight }.count)
                XCTAssertEqual(counts.failed, loaded.filter { $0.status == .failed }.count)
                XCTAssertEqual(
                    counts.blockedEntityKinds.map(\.rawValue).sorted(),
                    loaded.filter { $0.status == .blocked }.map(\.entityKindRaw).sorted()
                )
            }
            XCTAssertEqual(SyncOutboxCounts.fetch(ownerTokenIdentifier: nil, context: context), SyncOutboxCounts())
            try context.save()
        }
    }

    /// A push saves only every 25 uploads; the count must not wait for that.
    func testCountsFollowUnsavedChanges() throws {
        let context = ModelContext(try SwiftDataTestSupport.makeInMemoryContainer())
        context.autosaveEnabled = false
        let entries = (0..<4).map { _ in insertEntry(owner: ownerA, into: context) }
        try context.save()
        func counts() -> SyncOutboxCounts {
            SyncOutboxCounts.fetch(ownerTokenIdentifier: ownerA, context: context)
        }
        XCTAssertEqual(counts().waiting, 4)

        entries[0].status = .inFlight
        XCTAssertEqual(counts().waiting, 4)
        context.delete(entries[0])
        XCTAssertEqual(counts().waiting, 3)
        entries[1].status = .failed
        entries[2].status = .blocked
        XCTAssertEqual(counts().waiting, 1)
        XCTAssertEqual(counts().failed, 1)
        XCTAssertEqual(counts().blockedEntityKinds, [.loggedSet])
        entries[2].status = .pending
        insertEntry(owner: nil, into: context)
        XCTAssertEqual(counts().waiting, 3)
        XCTAssertEqual(counts().blockedEntityKinds, [])
        XCTAssertTrue(context.hasChanges)
    }

    /// The first save shows at once. Saves during the pause after it share one
    /// recount, which sees the last of them.
    func testIdleRecountsOnceForSavesThatArriveTogether() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = ModelContext(container)
        var waiting: [Int] = []
        var pauses = 0
        await SyncOutboxRecount.run(container: container, isSyncing: false, pause: {
            pauses += 1
            switch pauses {
            case 1: for _ in 0..<3 { try self.saveNewEntry(in: context) }
            case 2: try self.saveNewEntry(in: context)
            default: throw CancellationError()
            }
        }, recount: {
            waiting.append(SyncOutboxCounts.fetch(ownerTokenIdentifier: self.ownerA, context: context).waiting)
            if waiting.count == 1 { try? self.saveNewEntry(in: context) }
        })
        XCTAssertEqual(waiting, [0, 1, 4, 5])
    }

    /// Another context's save counts, such as a local-data reset's. Another
    /// store's doesn't.
    func testIdleRecountsOnlyForSavesToItsOwnStore() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = ModelContext(container)
        let sameStore = ModelContext(container)
        let otherStore = ModelContext(try SwiftDataTestSupport.makeInMemoryContainer())
        var waiting: [Int] = []
        await SyncOutboxRecount.run(container: container, isSyncing: false, pause: {
            guard waiting.count == 2 else { throw CancellationError() }
            try self.saveNewEntry(in: otherStore)
            // Runs once the recount is waiting for the next save.
            Task { try self.saveNewEntry(in: sameStore) }
        }, recount: {
            waiting.append(SyncOutboxCounts.fetch(ownerTokenIdentifier: self.ownerA, context: context).waiting)
            if waiting.count == 1 { try? self.saveNewEntry(in: sameStore) }
        })
        XCTAssertEqual(waiting, [0, 1, 2])
    }

    func testRunningSyncRecountsAfterEachPauseWithoutASave() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let entries = (0..<3).map { _ in insertEntry(owner: ownerA, into: context) }
        try context.save()
        var waiting: [Int] = []
        var pauses = 0
        await SyncOutboxRecount.run(container: container, isSyncing: true, pause: {
            guard pauses < 3 else { throw CancellationError() }
            context.delete(entries[pauses])
            pauses += 1
        }, recount: {
            waiting.append(SyncOutboxCounts.fetch(ownerTokenIdentifier: self.ownerA, context: context).waiting)
        })
        XCTAssertEqual(waiting, [3, 2, 1, 0])
    }

    /// Leaving Settings cancels the task, which must end the wait for saves.
    func testCancellingStopsRecounting() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = ModelContext(container)
        var recounts = 0
        let (started, continuation) = AsyncStream.makeStream(of: Void.self)
        let task = Task {
            await SyncOutboxRecount.run(container: container, isSyncing: false) {
                recounts += 1
                continuation.yield()
            }
        }
        for await _ in started { break }
        task.cancel()
        await task.value
        try saveNewEntry(in: context)
        XCTAssertEqual(recounts, 1)
    }

    private func saveNewEntry(in context: ModelContext) throws {
        insertEntry(owner: ownerA, into: context)
        try context.save()
    }

    @discardableResult
    private func insertEntry(
        status: String = SyncOutboxStatus.pending.rawValue,
        kind: String = SyncEntityKind.loggedSet.rawValue,
        owner: String?,
        into context: ModelContext
    ) -> SyncOutboxEntry {
        let entry = SyncOutboxEntry(entityKind: .loggedSet, entityID: UUID(), operation: .update, ownerTokenIdentifier: owner)
        entry.statusRaw = status
        entry.entityKindRaw = kind
        context.insert(entry)
        return entry
    }

    private func loadedEntries(owner: String, context: ModelContext) throws -> [SyncOutboxEntry] {
        try context.fetch(FetchDescriptor<SyncOutboxEntry>()).filter { entry in
            entry.isActive
                && entry.entityKind?.isV1Synced == true
                && (entry.ownerTokenIdentifier == owner || entry.ownerTokenIdentifier == nil)
        }
    }
}
