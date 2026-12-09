import Foundation
import XCTest
@testable import BarosCore

final class WatchWorkoutMessageTests: XCTestCase {
    private let workoutID = UUID(uuidString: "6F1C2B9E-4E0A-4C51-9B7E-2D6A1F3C8E01")!
    private let token = UUID(uuidString: "0B8E5D3A-7C21-4F6E-A9D4-5E2B1C7F9A02")!
    private let sessionID = UUID(uuidString: "C4A9E7F1-2B3D-4E5F-8A6B-9C0D1E2F3A03")!
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    func testEveryMessageRoundTrips() throws {
        let messages: [WatchWorkoutMessage] = [
            .readyForClaim(sessionID: sessionID, sessionStartedAt: date),
            .launchFailed(attemptedAt: date),
            .declineClaim(sessionID: sessionID),
            .abandonLaunch(requestedAt: date, abandonedAt: date.addingTimeInterval(20)),
            .claim(workoutID: workoutID, startedAt: date, token: token, syncVersion: 7, sessionID: sessionID),
            .command(.finish(workoutID: workoutID, token: token, endedAt: date)),
            .command(.discard(workoutID: workoutID, token: token)),
            .continueRecording(workoutID: workoutID),
            .acknowledged(workoutID: workoutID, token: token, outcome: .savedWhileLocked),
            .statusRequest(workoutID: workoutID, token: token, isEndRequest: true),
            .heartRate(workoutID: workoutID, beatsPerMinute: 132, measuredAt: date),
        ]
        for message in messages {
            let data = try XCTUnwrap(message.encoded())
            XCTAssertEqual(try WatchWorkoutMessage(data: data), message)
        }
    }

    func testAMessageFromANewerBuildIsRejectedAsUnsupported() throws {
        let data = try XCTUnwrap(#"{"message":{"futureCase":{}},"version":2}"#.data(using: .utf8))

        XCTAssertThrowsError(try WatchWorkoutMessage(data: data)) { error in
            XCTAssertEqual(error as? WatchWorkoutMessage.DecodingError, .unsupportedVersion(2))
        }
    }

    func testDataWithoutAValidVersionIsMalformed() throws {
        let decline = #"{"declineClaim":{"sessionID":"C4A9E7F1-2B3D-4E5F-8A6B-9C0D1E2F3A03"}}"#
        for json in [decline, #"{"message":\#(decline),"version":0}"#] {
            let data = try XCTUnwrap(json.data(using: .utf8))

            XCTAssertThrowsError(try WatchWorkoutMessage(data: data), json) { error in
                XCTAssertEqual(error as? WatchWorkoutMessage.DecodingError, .malformed, json)
            }
        }
    }

    /// The iPhone skips queueing a transfer whose bytes match one already waiting.
    func testIdenticalMessagesEncodeToIdenticalSortedBytes() throws {
        let first = WatchWorkoutMessage.command(.discard(workoutID: workoutID, token: token))
        let second = WatchWorkoutMessage.command(.discard(workoutID: workoutID, token: token))

        let data = try XCTUnwrap(first.encoded())
        XCTAssertEqual(data, second.encoded())
        XCTAssertEqual(
            String(decoding: data, as: UTF8.self),
            #"{"message":{"command":{"_0":{"discard":{"token":"0B8E5D3A-7C21-4F6E-A9D4-5E2B1C7F9A02","#
                + #""workoutID":"6F1C2B9E-4E0A-4C51-9B7E-2D6A1F3C8E01"}}}},"version":1}"#
        )
    }
}
