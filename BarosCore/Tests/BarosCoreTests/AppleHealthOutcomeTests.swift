import Foundation
import XCTest
@testable import BarosCore

/// The privacy boundary of Apple Health outcome reports. Which outcome each path reports is tested
/// alongside the path, in `AppleHealthWorkoutReconcilerTests` and `AppleHealthWatchWriterTests`.
final class AppleHealthOutcomeTests: XCTestCase {
    func testEveryOutcomeCarriesOnlyEnumeratedTags() {
        var outcomes: [AppleHealthOutcome] = [.watchAcknowledgementDiscarded]
        outcomes += AppleHealthWatchFailure.allCases.map { .watchAcknowledgementFailed($0) }
        for writer in AppleHealthOutcome.Writer.allCases {
            for method in AppleHealthOutcome.SaveMethod.allCases {
                outcomes += [.saved(by: writer, method: method, isConfirmed: true),
                             .saved(by: writer, method: method, isConfirmed: false)]
            }
        }
        outcomes += AppleHealthOutcome.AbandonReason.allCases.map { .abandoned($0) }
        outcomes += AppleHealthWatchLaunchFailure.allCases.map { .watchLaunchFellBack($0) }

        for outcome in outcomes {
            XCTAssertEqual(Set(outcome.tags.keys), Set(AppleHealthOutcome.allowedTagValues.keys), "\(outcome)")
            for (key, value) in outcome.tags {
                XCTAssertTrue(AppleHealthOutcome.allowedTagValues[key]?.contains(value) == true, "\(key)=\(value)")
            }
            XCTAssertEqual(outcome.fingerprint, ["baros-apple-health-v1", outcome.name, outcome.writer, outcome.detail])
        }
    }
}

@MainActor
final class RecordingAppleHealthOutcomeReporter: AppleHealthOutcomeReporting {
    private(set) var recorded: [AppleHealthOutcome] = []

    func record(_ outcome: AppleHealthOutcome) {
        recorded.append(outcome)
    }
}
