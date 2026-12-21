import Sentry
import XCTest
@testable import Baros
@testable import BarosCore

@MainActor
final class SentryAppleHealthOutcomeReporterTests: XCTestCase {
    func testUnitTestOutcomesCannotSendEvenWithProductionSentryEnabled() {
        let info: [String: Any] = ["SentryDSN": "https://public@example.com/1",
                                   "SentryEnabled": "YES", "BarosEnvironment": "Production"]
        XCTAssertTrue(SentryRuntimeConfiguration(info: info).isEnabled)
        let reporter = SentryAppleHealthOutcomeReporter(info: info, send: { _ in
            XCTFail("A unit-test outcome must not reach Sentry")
        })
        reporter.record(.watchAcknowledgementFailed(.session))
    }

    func testScrubberKeepsOnlyTheOutcomeTagsAndDropsAnythingPersonal() throws {
        let event = SentryAppleHealthEvent.make(.saved(by: .watch, method: .liveSession, isConfirmed: false))
        event.tags?["distribution_channel"] = "testflight"
        // The scope's screen tag and context, which the SDK adds to every event while a screen is known.
        event.tags?["ui_surface"] = "active_workout"
        event.context = ["os": ["name": "iOS"], "workout": ["heart_rate": 150], "trace": ["trace_id": "private-trace"],
                         "ui": ["surface": "active_workout"]]
        event.user = User(userId: "private-user")
        event.extra = ["workout_id": "private-id"]
        event.breadcrumbs = [SentryUIHangContextSink.makeBreadcrumb(.addExercisePresented)]

        let scrubbed = try XCTUnwrap(SentryEventScrubber.scrub(event))

        XCTAssertEqual(scrubbed.level, .warning, "An unconfirmed save is where a missing copy starts")
        XCTAssertEqual(scrubbed.message?.formatted, "Apple Health Outcome")
        XCTAssertEqual(scrubbed.tags, ["component": "apple_health", "schema_version": "1", "outcome": "saved",
                                      "writer": "watch", "detail": "live_session", "save_confirmed": "false",
                                      "distribution_channel": "testflight"])
        XCTAssertEqual(scrubbed.fingerprint, ["baros-apple-health-v1", "saved", "watch", "live_session"])
        XCTAssertEqual(Set(scrubbed.context?.keys ?? Dictionary<String, [String: Any]>().keys), ["os"])
        XCTAssertNil(scrubbed.user)
        XCTAssertNil(scrubbed.extra)
        XCTAssertNil(scrubbed.breadcrumbs)
    }

    func testTestFlightDistinguishesSkippedLaunchesFromLaunchAndReadinessFailures() throws {
        let failures: [AppleHealthWatchLaunchFailure] = [.watchUnavailable, .activationFailed, .activationTimedOut, .launchFailed, .timedOut]
        let details = try failures.map { failure in
            let event = SentryAppleHealthEvent.make(.watchLaunchFellBack(failure))
            event.tags?["distribution_channel"] = "testflight"
            let scrubbed = try XCTUnwrap(SentryAppleHealthEvent.scrub(event))
            return try XCTUnwrap(scrubbed.tags?["detail"])
        }
        XCTAssertEqual(details, ["skipped_unavailable", "skipped_activation_failed", "skipped_activation_timeout", "launch_failed", "timed_out"])
    }

    func testWatchFailuresKeepTheirStageWithoutADistributionChannel() throws {
        let failures: [AppleHealthWatchFailure] = [.beginCollection, .addMetadata, .session, .anotherWorkout, .finish, .missingSession, .unknown]
        let details = try failures.map { failure in
            let event = SentryAppleHealthEvent.make(.watchAcknowledgementFailed(failure))
            let scrubbed = try XCTUnwrap(SentryEventScrubber.scrub(event))
            XCTAssertEqual(scrubbed.level, .error)
            XCTAssertEqual(scrubbed.tags?["outcome"], "watch_acknowledgement_failed")
            return try XCTUnwrap(scrubbed.tags?["detail"])
        }
        XCTAssertEqual(details, ["begin_collection", "add_metadata", "session_failed", "another_workout", "finish_failed", "missing_session", "none"])
    }

    func testScrubberRejectsAnEventWithAnUnknownTagOrValue() {
        let extraTag = SentryAppleHealthEvent.make(.abandoned(.writingOff))
        extraTag.tags?["workout_id"] = UUID().uuidString
        XCTAssertNil(SentryEventScrubber.scrub(extraTag))

        let unknownValue = SentryAppleHealthEvent.make(.watchAcknowledgementFailed(.addMetadata))
        unknownValue.tags?["detail"] = "raw error text"
        unknownValue.fingerprint = ["baros-apple-health-v1", "watch_acknowledgement_failed", "watch", "raw error text"]
        XCTAssertNil(SentryEventScrubber.scrub(unknownValue))
    }
}
