import Foundation
import XCTest
@testable import BarosCore

/// The ledger's stored format is a contract with every installed build: a ledger it can't read loses the
/// link between saved workouts and their Health copies, so edits and deletes stop reaching Health.
@MainActor
final class AppleHealthLedgerFormatTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "AppleHealthLedgerFormatTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private static func id(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number))!
    }

    /// One entry per state, exactly as TestFlight build 212 wrote them.
    private static let storedEntries = #"""
    {"state":{"observed":{}},"workoutID":"00000000-0000-0000-0000-000000000001"}
    {"state":{"observed":{"_0":{"startedAt":800000000,"syncVersion":7}}},"workoutID":"00000000-0000-0000-0000-000000000002"}
    {"state":{"launchingPairedDevice":{"_0":{"startedAt":800000000,"syncVersion":7}}},"workoutID":"00000000-0000-0000-0000-000000000003"}
    {"state":{"recording":{"_0":{"startedAt":800000000,"syncVersion":7}}},"workoutID":"00000000-0000-0000-0000-000000000004"}
    {"state":{"recording":{}},"workoutID":"00000000-0000-0000-0000-000000000005"}
    {"state":{"sessionLost":{"_0":{"startedAt":800000000,"syncVersion":7}}},"workoutID":"00000000-0000-0000-0000-000000000006"}
    {"state":{"pairedDeviceRecording":{"_1":{"startedAt":800000000,"syncVersion":7},"token":"AAAAAAAA-0000-0000-0000-000000000001"}},"workoutID":"00000000-0000-0000-0000-000000000007"}
    {"state":{"awaitingPairedDevice":{"_1":{"finish":{"endedAt":800003000,"startedAt":800000000,"syncVersion":9}},"token":"AAAAAAAA-0000-0000-0000-000000000001"}},"workoutID":"00000000-0000-0000-0000-000000000008"}
    {"state":{"awaitingPairedDevice":{"_1":{"discard":{}},"token":"AAAAAAAA-0000-0000-0000-000000000001"}},"workoutID":"00000000-0000-0000-0000-000000000009"}
    {"state":{"saved":{"_0":{"endedAt":800003000,"isSaveConfirmed":false,"startedAt":800000000,"syncVersion":8,"writer":{"pairedDevice":{"token":"AAAAAAAA-0000-0000-0000-000000000001"}}}}},"workoutID":"00000000-0000-0000-0000-000000000010"}
    {"state":{"saved":{"_0":{"isSaveConfirmed":true,"writer":{"thisDevice":{}}}}},"workoutID":"00000000-0000-0000-0000-000000000011"}
    {"state":{"deletingWithWorkout":{"_0":{"isSaveConfirmed":true,"writer":{"thisDevice":{}}}}},"workoutID":"00000000-0000-0000-0000-000000000012"}
    {"state":{"deletedWithWorkout":{"_0":{"endedAt":800003000,"isSaveConfirmed":false,"startedAt":800000000,"syncVersion":8,"writer":{"pairedDevice":{"token":"AAAAAAAA-0000-0000-0000-000000000001"}}}}},"workoutID":"00000000-0000-0000-0000-000000000013"}
    {"state":{"removedInHealth":{"_0":{"thisDevice":{}}}},"workoutID":"00000000-0000-0000-0000-000000000014"}
    {"state":{"abandoned":{"_0":{"pairedDevice":{"token":"AAAAAAAA-0000-0000-0000-000000000001"}}}},"workoutID":"00000000-0000-0000-0000-000000000015"}
    {"state":{"abandoned":{}},"workoutID":"00000000-0000-0000-0000-000000000016"}
    """#.split(separator: "\n").map(String.init)

    private static var expectedStates: [AppleHealthLedgerEntry.State] {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let end = start.addingTimeInterval(3000)
        let token = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
        let session = AppleHealthLedgerEntry.Session(startedAt: start, syncVersion: 7)
        let watchCopy = AppleHealthLedgerEntry.HealthCopy(
            writer: .pairedDevice(token: token), syncVersion: 8, startedAt: start, endedAt: end, isSaveConfirmed: false
        )
        let ownCopy = AppleHealthLedgerEntry.HealthCopy(
            writer: .thisDevice, syncVersion: nil, startedAt: nil, endedAt: nil, isSaveConfirmed: true
        )
        return [
            .observed(nil), .observed(session), .launchingPairedDevice(session), .recording(session), .recording(nil),
            .sessionLost(session), .pairedDeviceRecording(token: token, session),
            .awaitingPairedDevice(token: token, .finish(startedAt: start, endedAt: end, syncVersion: 9)),
            .awaitingPairedDevice(token: token, .discard), .saved(watchCopy), .saved(ownCopy),
            .deletingWithWorkout(ownCopy), .deletedWithWorkout(watchCopy), .removedInHealth(.thisDevice),
            .abandoned(.pairedDevice(token: token)), .abandoned(nil),
        ]
    }

    private func store(_ entries: [String]) {
        defaults.set(Data("[\(entries.joined(separator: ","))]".utf8), forKey: AppleHealthLedgerStore.standardKey)
    }

    func testEveryStateWrittenByAnInstalledBuildStillLoads() {
        store(Self.storedEntries)

        let ledger = AppleHealthLedgerStore(defaults: defaults)

        XCTAssertEqual(ledger.entries.count, Self.expectedStates.count)
        for (index, expected) in Self.expectedStates.enumerated() {
            XCTAssertEqual(ledger.entry(for: Self.id(index + 1))?.state, expected, "Entry \(index + 1)")
        }
    }

    func testAnEntryThisBuildCantReadCostsOnlyThatEntry() {
        // For example, a state added by a later build that was installed and then rolled back.
        let unreadable = #"{"state":{"handedOff":{}},"workoutID":"00000000-0000-0000-0000-000000000099"}"#
        store([unreadable] + Self.storedEntries)

        let ledger = AppleHealthLedgerStore(defaults: defaults)

        XCTAssertEqual(ledger.entries.count, Self.expectedStates.count)
        XCTAssertEqual(ledger.entry(for: Self.id(10))?.state, Self.expectedStates[9], "A saved copy keeps its link")
    }
}
