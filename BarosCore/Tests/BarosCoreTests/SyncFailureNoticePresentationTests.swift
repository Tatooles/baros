import SwiftData
import XCTest
@testable import BarosCore

final class SyncFailureNoticePresentationTests: XCTestCase {
    func testShowsCurrentFailureWhenItHasNotBeenDismissed() {
        let presentation = SyncFailureNoticePresentation()

        XCTAssertTrue(
            presentation.shouldShowNotice(
                showsGlobalFailureNotice: true,
                currentFailureSignature: "failure-a",
                dismissedFailureSignature: nil
            )
        )
    }

    func testHidesCurrentFailureAfterDismissal() {
        let presentation = SyncFailureNoticePresentation()

        XCTAssertFalse(
            presentation.shouldShowNotice(
                showsGlobalFailureNotice: true,
                currentFailureSignature: "failure-a",
                dismissedFailureSignature: "failure-a"
            )
        )
    }

    func testNewFailureSignatureShowsAfterPreviousDismissal() {
        let presentation = SyncFailureNoticePresentation()

        XCTAssertTrue(
            presentation.shouldShowNotice(
                showsGlobalFailureNotice: true,
                currentFailureSignature: "failure-b",
                dismissedFailureSignature: "failure-a"
            )
        )
    }

    func testDismissRecordsCurrentFailureSignature() {
        let presentation = SyncFailureNoticePresentation()

        XCTAssertEqual(
            presentation.dismissedSignature(
                currentFailureSignature: "failure-a",
                dismissedFailureSignature: nil
            ),
            "failure-a"
        )
    }

    // MARK: Reported entries

    @MainActor
    func testReportsOnlyThisAccountsAndUnclaimedFailures() throws {
        let context = ModelContext(try SwiftDataTestSupport.makeInMemoryContainer())
        func entry(_ status: SyncOutboxStatus, owner: String?, kind: SyncEntityKind = .loggedSet) -> SyncOutboxEntry {
            let entry = SyncOutboxEntry(
                entityKind: kind, entityID: UUID(), operation: .update, status: status,
                ownerTokenIdentifier: owner, createdAt: .distantPast, updatedAt: .distantPast
            )
            context.insert(entry)
            return entry
        }
        let failed = entry(.failed, owner: "issuer|a")
        let blocked = entry(.blocked, owner: "issuer|a", kind: .exercise)
        let unclaimed = entry(.failed, owner: nil)
        let otherAccount = entry(.failed, owner: "issuer|b")
        // The query can still hold an entry whose status has just changed.
        let retried = entry(.pending, owner: "issuer|a")
        let localOnlyKind = entry(.failed, owner: "issuer|a", kind: .seedMetadata)
        let all = [failed, blocked, unclaimed, otherAccount, retried, localOnlyKind]
        let presentation = SyncFailureNoticePresentation()

        func reported(to owner: String?) -> [UUID] {
            presentation.reportedEntries(in: all, ownerTokenIdentifier: owner).map(\.id)
        }
        XCTAssertEqual(reported(to: "issuer|a"), [failed.id, blocked.id, unclaimed.id])
        XCTAssertEqual(reported(to: "issuer|b"), [unclaimed.id, otherAccount.id])
        XCTAssertEqual(reported(to: nil), [], "Signed out, nothing is reported.")
    }

    // MARK: Failure signature

    @MainActor
    func testSignatureHoldsForTheSameFailureAndChangesForANewOne() throws {
        let context = ModelContext(try SwiftDataTestSupport.makeInMemoryContainer())
        let first = SyncOutboxEntry(entityKind: .loggedSet, entityID: UUID(), operation: .update, status: .failed,
                                    createdAt: .distantPast, updatedAt: Date(timeIntervalSince1970: 100))
        let second = SyncOutboxEntry(entityKind: .exercise, entityID: UUID(), operation: .create, status: .blocked,
                                     createdAt: .distantPast, updatedAt: Date(timeIntervalSince1970: 200))
        context.insert(first)
        context.insert(second)
        let failure = SyncScheduler.Failure(message: "Timed out", occurredAt: Date(timeIntervalSince1970: 300), reason: .syncError)
        let presentation = SyncFailureNoticePresentation()
        func signature(_ lastFailure: SyncScheduler.Failure?, _ entries: [SyncOutboxEntry]) -> String? {
            presentation.failureSignature(lastFailure: lastFailure, failedEntries: entries)
        }
        let dismissed = try XCTUnwrap(signature(failure, [first, second]))

        XCTAssertEqual(signature(failure, [second, first]), dismissed, "The query returns entries in any order.")

        let laterFailure = SyncScheduler.Failure(
            message: "Timed out", occurredAt: Date(timeIntervalSince1970: 301), reason: .syncError
        )
        XCTAssertNotEqual(signature(laterFailure, [first, second]), dismissed, "The same error again is a new failure.")
        XCTAssertNotEqual(signature(nil, [first, second]), dismissed)
        XCTAssertNotEqual(signature(failure, [first]), dismissed)

        first.attemptCount += 1
        XCTAssertNotEqual(signature(failure, [first, second]), dismissed, "Another refused attempt is a new failure.")
        first.attemptCount -= 1
        XCTAssertEqual(signature(failure, [first, second]), dismissed)
        second.status = .failed
        XCTAssertNotEqual(signature(failure, [first, second]), dismissed)

        XCTAssertNil(signature(nil, []))
    }
}
