import XCTest
@testable import BarosCore

final class FirstRunExperienceStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "FirstRunExperienceStoreTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    @MainActor
    func testStoreStartsWithIncompleteOnboardingAndNoSeenRelease() {
        let store = FirstRunExperienceStore(defaults: defaults)

        XCTAssertEqual(
            store.state,
            LaunchExperienceState(
                hasCompletedOnboarding: false,
                lastProcessedAppVersion: nil,
                lastSeenWhatsNewVersion: nil
            )
        )
    }

    @MainActor
    func testCompletingOnboardingConsumesCurrentReleaseHighlights() {
        let store = FirstRunExperienceStore(defaults: defaults)
        let release = WhatsNewRelease(version: "1.5", highlights: [])

        store.markOnboardingCompleted(currentVersion: "1.5", whatsNew: release)

        XCTAssertEqual(
            store.state,
            LaunchExperienceState(
                hasCompletedOnboarding: true,
                lastProcessedAppVersion: "1.5",
                lastSeenWhatsNewVersion: "1.5"
            )
        )
        XCTAssertNil(LaunchExperienceCoordinator.nextPresentation(
            state: store.state, currentVersion: "1.5", whatsNew: release
        ))
    }

    @MainActor
    func testCompletingOnboardingOnAReleaseWithoutHighlightsMarksNoneSeen() {
        let store = FirstRunExperienceStore(defaults: defaults)

        store.markOnboardingCompleted(currentVersion: "1.1", whatsNew: WhatsNewRelease(version: "1.0", highlights: []))

        XCTAssertEqual(
            store.state,
            LaunchExperienceState(
                hasCompletedOnboarding: true,
                lastProcessedAppVersion: "1.1",
                lastSeenWhatsNewVersion: nil
            )
        )
    }

    @MainActor
    func testExistingUserSeesNewReleaseHighlightsOnce() {
        let store = FirstRunExperienceStore(defaults: defaults)
        store.markOnboardingCompleted(currentVersion: "1.4", whatsNew: WhatsNewRelease(version: "1.4", highlights: []))
        let release = WhatsNewRelease(version: "1.5", highlights: [])

        XCTAssertEqual(
            LaunchExperienceCoordinator.nextPresentation(
                state: store.state, currentVersion: "1.5", whatsNew: release
            ),
            .whatsNew(release)
        )

        store.markWhatsNewSeen(version: release.version)
        store.markAppVersionProcessed("1.5")

        XCTAssertNil(LaunchExperienceCoordinator.nextPresentation(
            state: FirstRunExperienceStore(defaults: defaults).state, currentVersion: "1.5", whatsNew: release
        ))
    }

    @MainActor
    func testResetForUITestingClearsStoredValues() {
        let store = FirstRunExperienceStore(defaults: defaults)
        store.markOnboardingCompleted(currentVersion: "1.0", whatsNew: WhatsNewRelease(version: "1.0", highlights: []))

        FirstRunExperienceStore.resetForUITestingIfRequested(
            arguments: ["--uitest-reset-first-run-experience"],
            defaults: defaults
        )

        XCTAssertEqual(
            store.state,
            LaunchExperienceState(
                hasCompletedOnboarding: false,
                lastProcessedAppVersion: nil,
                lastSeenWhatsNewVersion: nil
            )
        )
    }

    @MainActor
    func testMarkSeenForUITestingMarksCurrentReleaseProcessedAndSeen() {
        let store = FirstRunExperienceStore(defaults: defaults)

        FirstRunExperienceStore.markSeenForUITestingIfRequested(
            arguments: ["--uitest-skip-first-run-experience"],
            defaults: defaults
        )

        XCTAssertEqual(
            store.state,
            LaunchExperienceState(
                hasCompletedOnboarding: true,
                lastProcessedAppVersion: AppBuildInfo.current.version,
                lastSeenWhatsNewVersion: nil
            )
        )
    }

    @MainActor
    func testResetForUITestingTakesPrecedenceOverSkip() {
        let store = FirstRunExperienceStore(defaults: defaults)

        FirstRunExperienceStore.resetForUITestingIfRequested(
            arguments: ["--uitest-reset-first-run-experience", "--uitest-skip-first-run-experience"],
            defaults: defaults
        )
        FirstRunExperienceStore.markSeenForUITestingIfRequested(
            arguments: ["--uitest-reset-first-run-experience", "--uitest-skip-first-run-experience"],
            defaults: defaults
        )

        XCTAssertEqual(
            store.state,
            LaunchExperienceState(
                hasCompletedOnboarding: false,
                lastProcessedAppVersion: nil,
                lastSeenWhatsNewVersion: nil
            )
        )
    }
}
