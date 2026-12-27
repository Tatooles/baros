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
            .declineClaim(sessionID: sessionID, isIPhoneRecording: true),
            .abandonLaunch(requestedAt: date, abandonedAt: date.addingTimeInterval(20)),
            .abandonLaunch(requestedAt: date, abandonedAt: date.addingTimeInterval(20), isIPhoneRecording: false),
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

    /// A Watch or iPhone on a build before #553 can be paired with one after it, in either direction.
    func testIPhoneRecordingFlagReadsAcrossBuilds() throws {
        let olderDecline = #"{"message":{"declineClaim":{"sessionID":"C4A9E7F1-2B3D-4E5F-8A6B-9C0D1E2F3A03"}},"version":1}"#
        XCTAssertEqual(try WatchWorkoutMessage(data: Data(olderDecline.utf8)), .declineClaim(sessionID: sessionID, isIPhoneRecording: nil))

        /// The cases an older build decodes, without the flag.
        enum OlderMessage: Decodable, Equatable {
            case declineClaim(sessionID: UUID)
            case abandonLaunch(requestedAt: Date, abandonedAt: Date)
        }
        struct OlderEnvelope: Decodable { let message: OlderMessage }
        let newer: [(WatchWorkoutMessage, OlderMessage)] = [
            (.declineClaim(sessionID: sessionID, isIPhoneRecording: true), .declineClaim(sessionID: sessionID)),
            (.abandonLaunch(requestedAt: date, abandonedAt: date, isIPhoneRecording: true), .abandonLaunch(requestedAt: date, abandonedAt: date)),
        ]
        for (message, older) in newer {
            let data = try XCTUnwrap(message.encoded())
            XCTAssertEqual(try JSONDecoder().decode(OlderEnvelope.self, from: data).message, older)
        }
    }

    func testFailureDetailIsOptionalAcrossBuilds() throws {
        enum OlderMessage: Decodable, Equatable {
            case acknowledged(workoutID: UUID, token: UUID, outcome: AppleHealthWatchOutcome)
        }
        struct OlderEnvelope: Decodable { let message: OlderMessage }

        let message = WatchWorkoutMessage.acknowledged(workoutID: workoutID, token: token, outcome: .failed, failure: .anotherWorkout)
        let data = try XCTUnwrap(message.encoded())
        XCTAssertEqual(try WatchWorkoutMessage(data: data), message)
        XCTAssertEqual(try JSONDecoder().decode(OlderEnvelope.self, from: data).message,
                       .acknowledged(workoutID: workoutID, token: token, outcome: .failed))

        let old = #"{"message":{"acknowledged":{"workoutID":"\#(workoutID)","token":"\#(token)","outcome":"failed"}},"version":1}"#
        XCTAssertEqual(try WatchWorkoutMessage(data: Data(old.utf8)),
                       .acknowledged(workoutID: workoutID, token: token, outcome: .failed))
        for detail in [#""future_reason""#, "42"] {
            let future = String(decoding: data, as: UTF8.self).replacingOccurrences(of: #""another_workout""#, with: detail)
            XCTAssertEqual(try WatchWorkoutMessage(data: Data(future.utf8)),
                           .acknowledged(workoutID: workoutID, token: token, outcome: .failed, failure: .unknown))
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
