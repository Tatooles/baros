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
    func testCompletingOnboardingConsumesCurrentReleaseHighlights() throws {
        let store = FirstRunExperienceStore(defaults: defaults)
        let release = try XCTUnwrap(AppReleaseCatalog.release(for: "1.6"))

        store.markOnboardingCompleted(
            currentRelease: release
        )

        XCTAssertEqual(
            store.state,
            LaunchExperienceState(
                hasCompletedOnboarding: true,
                lastProcessedAppVersion: "1.6",
                lastSeenWhatsNewVersion: "1.6"
            )
        )
        XCTAssertNil(
            LaunchExperienceCoordinator.nextPresentation(
                state: store.state,
                currentRelease: release
            )
        )
    }

    @MainActor
    func testExistingUserSeesNewReleaseHighlightsOnce() throws {
        let store = FirstRunExperienceStore(defaults: defaults)
        store.markOnboardingCompleted(
            currentRelease: AppReleaseDefinition(version: "1.5", whatsNewSheet: .version1_6)
        )
        let release = try XCTUnwrap(AppReleaseCatalog.release(for: "1.6"))
        let whatsNew = try XCTUnwrap(release.whatsNew)

        XCTAssertEqual(
            LaunchExperienceCoordinator.nextPresentation(
                state: store.state,
                currentRelease: release
            ),
            .whatsNew(whatsNew)
        )

        store.markWhatsNewSeen(version: whatsNew.version)
        store.markAppVersionProcessed("1.6")

        XCTAssertNil(
            LaunchExperienceCoordinator.nextPresentation(
                state: FirstRunExperienceStore(defaults: defaults).state,
                currentRelease: release
            )
        )
    }

    @MainActor
    func testExistingUserHasNoPresentationForReleaseWithoutHighlights() throws {
        let store = FirstRunExperienceStore(defaults: defaults)
        store.markOnboardingCompleted(
            currentRelease: try XCTUnwrap(AppReleaseCatalog.release(for: "1.6"))
        )

        XCTAssertNil(
            LaunchExperienceCoordinator.nextPresentation(
                state: store.state,
                currentRelease: try XCTUnwrap(AppReleaseCatalog.release(for: "1.7"))
            )
        )

        store.markAppVersionProcessed("1.7")

        XCTAssertEqual(store.state.lastProcessedAppVersion, "1.7")
    }

    @MainActor
    func testResetForUITestingClearsStoredValues() throws {
        let store = FirstRunExperienceStore(defaults: defaults)
        store.markOnboardingCompleted(
            currentRelease: try XCTUnwrap(AppReleaseCatalog.release(for: "1.6"))
        )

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
                lastSeenWhatsNewVersion: AppReleaseCatalog.release(for: AppBuildInfo.current.version)?.whatsNew?.version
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
