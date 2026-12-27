import XCTest
@testable import BarosCore

final class LaunchExperienceCoordinatorTests: XCTestCase {
    func testLaunchPresentationWaitsForOwnerScopeResolution() {
        XCTAssertEqual(
            LaunchExperienceCoordinator.decision(
                currentOwnerState: .resolving(ownerTokenIdentifier: nil),
                activeWorkoutID: nil
            ),
            .deferUntilOwnerScopeResolves
        )
        XCTAssertEqual(
            LaunchExperienceCoordinator.decision(
                currentOwnerState: .resolving(ownerTokenIdentifier: "issuer|owner"),
                activeWorkoutID: nil
            ),
            .evaluateStore
        )
        XCTAssertEqual(
            LaunchExperienceCoordinator.decision(
                currentOwnerState: .active(ownerTokenIdentifier: "issuer|owner"),
                activeWorkoutID: nil
            ),
            .evaluateStore
        )
        XCTAssertEqual(
            LaunchExperienceCoordinator.decision(
                currentOwnerState: .localOnly,
                activeWorkoutID: nil
            ),
            .evaluateStore
        )
    }

    func testNewUserReceivesOnboardingInsteadOfCurrentReleaseHighlights() {
        XCTAssertEqual(
            presentation(onboarded: false, lastProcessed: nil, lastSeen: nil, current: "1.5", highlights: "1.5"),
            .onboarding
        )
    }

    func testExistingUserReceivesUnseenReleaseHighlightsAfterUpgrade() {
        XCTAssertEqual(
            presentation(lastProcessed: "1.1", lastSeen: nil, current: "1.2", highlights: "1.2"),
            .whatsNew(release("1.2"))
        )
        XCTAssertEqual(
            presentation(lastProcessed: "1.4", lastSeen: "1.4", current: "1.5", highlights: "1.5"),
            .whatsNew(release("1.5"))
        )
    }

    func testExistingUserDoesNotReceiveSeenReleaseHighlights() {
        XCTAssertNil(presentation(lastProcessed: "1.4", lastSeen: "1.5", current: "1.5", highlights: "1.5"))
    }

    func testReleaseWithoutItsOwnHighlightsPresentsNothing() {
        XCTAssertNil(presentation(lastProcessed: "1.0", lastSeen: "1.0", current: "1.1", highlights: "1.0"))
        XCTAssertNil(presentation(lastProcessed: nil, lastSeen: "1.0", current: "1.1", highlights: "1.0"))
        // A patch release doesn't repeat the minor release's highlights at launch.
        XCTAssertNil(presentation(lastProcessed: "1.4", lastSeen: "1.4", current: "1.5.1", highlights: "1.5"))
    }

    func testExistingUserDoesNotReceiveHighlightsAddedWithinSameAppVersion() {
        XCTAssertNil(presentation(lastProcessed: "1.0", lastSeen: nil, current: "1.0", highlights: "1.0"))
    }

    func testSignedOutLaunchStillPresentsOnboarding() {
        let incomplete = LaunchExperienceState(
            hasCompletedOnboarding: false,
            lastProcessedAppVersion: nil,
            lastSeenWhatsNewVersion: nil
        )

        XCTAssertFalse(
            LaunchExperienceCoordinator.shouldCompleteOnboardingSilently(
                state: incomplete,
                currentOwnerState: .localOnly
            )
        )
    }

    func testCompletedOnboardingIsNotCompletedAgainForSignedInLaunch() {
        let completed = LaunchExperienceState(
            hasCompletedOnboarding: true,
            lastProcessedAppVersion: "1.2",
            lastSeenWhatsNewVersion: "1.2"
        )

        XCTAssertFalse(
            LaunchExperienceCoordinator.shouldCompleteOnboardingSilently(
                state: completed,
                currentOwnerState: .active(ownerTokenIdentifier: "issuer|owner")
            )
        )
    }

    private func release(_ version: String) -> WhatsNewRelease {
        WhatsNewRelease(version: version, highlights: [])
    }

    private func presentation(
        onboarded: Bool = true,
        lastProcessed: String?,
        lastSeen: String?,
        current: String,
        highlights: String
    ) -> LaunchExperiencePresentation? {
        LaunchExperienceCoordinator.nextPresentation(
            state: LaunchExperienceState(
                hasCompletedOnboarding: onboarded,
                lastProcessedAppVersion: lastProcessed,
                lastSeenWhatsNewVersion: lastSeen
            ),
            currentVersion: current,
            whatsNew: release(highlights)
        )
    }
}
