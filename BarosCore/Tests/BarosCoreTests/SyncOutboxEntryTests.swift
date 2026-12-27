import SwiftData
import XCTest
@testable import BarosCore

@MainActor
final class SyncOutboxEntryTests: XCTestCase {
    func testSyncEntityKindRawValuesMatchConvexTablesForV1Scope() {
        XCTAssertEqual(SyncEntityKind.userSettings.rawValue, "userSettings")
        XCTAssertEqual(SyncEntityKind.exercise.rawValue, "exercises")
        XCTAssertEqual(SyncEntityKind.workoutSession.rawValue, "workoutSessions")
        XCTAssertEqual(SyncEntityKind.loggedExercise.rawValue, "loggedExercises")
        XCTAssertEqual(SyncEntityKind.loggedSet.rawValue, "loggedSets")
        XCTAssertEqual(SyncEntityKind.workoutTemplate.rawValue, "workoutTemplates")
        XCTAssertEqual(SyncEntityKind.healthDataLink.rawValue, "healthDataLinks")
        XCTAssertEqual(SyncEntityKind.seedMetadata.rawValue, "seedMetadata")
    }

    func testInvalidRawValuesDoNotProduceTypedOutboxWork() {
        let entityID = UUID(uuidString: "00000000-0000-0000-0000-000000000903")!
        let now = Date(timeIntervalSince1970: 500)
        let entry = SyncOutboxEntry(entityKind: .exercise, entityID: entityID, operation: .update, now: now)

        entry.entityKindRaw = "unknownTable"
        entry.operationRaw = "merge"
        entry.statusRaw = "paused"

        XCTAssertNil(entry.entityKind)
        XCTAssertNil(entry.operation)
        XCTAssertNil(entry.status)
        XCTAssertFalse(entry.isActive)
        XCTAssertFalse(entry.hasBeenAttempted)
    }

    func testOutboxEntryStateHelpersReflectStatusAndAttempts() {
        let entityID = UUID(uuidString: "00000000-0000-0000-0000-000000000904")!
        let createdAt = Date(timeIntervalSince1970: 600)
        let attemptedAt = Date(timeIntervalSince1970: 700)
        let refreshedAt = Date(timeIntervalSince1970: 800)
        let entry = SyncOutboxEntry(
            entityKind: .loggedSet,
            entityID: entityID,
            operation: .delete,
            status: .completed,
            createdAt: createdAt,
            updatedAt: createdAt,
            lastAttemptAt: attemptedAt,
            attemptCount: 1,
            lastErrorMessage: "timeout"
        )

        XCTAssertFalse(entry.isActive)
        XCTAssertTrue(entry.hasBeenAttempted)

        entry.refreshPending(now: refreshedAt)

        XCTAssertEqual(entry.status, .pending)
        XCTAssertTrue(entry.isActive)
        XCTAssertTrue(entry.hasBeenAttempted)
        XCTAssertEqual(entry.updatedAt, refreshedAt)
        XCTAssertNil(entry.lastErrorMessage)
    }

    /// The banner's query must return the failed and blocked rows for every
    /// owner and kind, and no others, including a status this build doesn't know.
    func testNeedsAttentionMatchesOnlyFailedAndBlockedEntries() throws {
        let context = ModelContext(try SwiftDataTestSupport.makeInMemoryContainer())
        let statuses = SyncOutboxStatus.allCases.map(\.rawValue) + ["paused", "Failed", ""]
        let kinds = SyncEntityKind.allCases.map(\.rawValue) + ["unknownTable"]
        for statusRaw in statuses {
            for kindRaw in kinds {
                for owner in ["issuer|owner_a", "issuer|owner_b", nil] {
                    let entry = SyncOutboxEntry(
                        entityKind: .loggedSet, entityID: UUID(), operation: .update, ownerTokenIdentifier: owner
                    )
                    entry.statusRaw = statusRaw
                    entry.entityKindRaw = kindRaw
                    context.insert(entry)
                }
            }
        }
        try context.save()

        let expected = try context.fetch(FetchDescriptor<SyncOutboxEntry>())
            .filter { $0.status == .failed || $0.status == .blocked }
        let fetched = try context.fetch(FetchDescriptor(predicate: SyncOutboxEntry.needsAttention))

        XCTAssertEqual(expected.count, 2 * kinds.count * 3)
        XCTAssertEqual(Set(fetched.map(\.id)), Set(expected.map(\.id)))
        XCTAssertEqual(fetched.count, expected.count)
    }

    func testNeedsAttentionFollowsStatusChangesBeforeAndAfterSaving() throws {
        let context = ModelContext(try SwiftDataTestSupport.makeInMemoryContainer())
        context.autosaveEnabled = false
        let entry = SyncOutboxEntry(entityKind: .loggedSet, entityID: UUID(), operation: .update)
        context.insert(entry)
        try context.save()

        func isFetched() throws -> Bool {
            try !context.fetch(FetchDescriptor(predicate: SyncOutboxEntry.needsAttention)).isEmpty
        }
        for (status, needsAttention) in [
            (SyncOutboxStatus.inFlight, false), (.failed, true), (.pending, false), (.blocked, true), (.completed, false),
        ] {
            entry.status = status
            XCTAssertEqual(try isFetched(), needsAttention, "\(status) unsaved")
            try context.save()
            XCTAssertEqual(try isFetched(), needsAttention, "\(status) saved")
        }
    }
}
