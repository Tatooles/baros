import XCTest
@testable import Baros

final class AppAppearancePreferenceStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "AppAppearancePreferenceStoreTests-\(UUID().uuidString)"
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
    func testFreshStoreDefaultsToDark() {
        let store = AppAppearancePreferenceStore(defaults: defaults)

        XCTAssertEqual(store.appearance, .dark)
    }

    @MainActor
    func testSelectionPersistsAcrossStoreInstances() {
        let store = AppAppearancePreferenceStore(defaults: defaults)

        store.appearance = .light

        XCTAssertEqual(AppAppearancePreferenceStore(defaults: defaults).appearance, .light)
    }

    @MainActor
    func testStoredSystemSelectionDecodes() {
        let key = "Baros.AppAppearance.preference"
        defaults.set("system", forKey: key)

        let store = AppAppearancePreferenceStore(defaults: defaults)

        XCTAssertEqual(store.appearance, .system)
    }

    @MainActor
    func testInvalidStoredValueFallsBackToDark() {
        let key = "Baros.AppAppearance.preference"
        defaults.set("sepia", forKey: key)

        let store = AppAppearancePreferenceStore(defaults: defaults)

        XCTAssertEqual(store.appearance, .dark)
    }

    func testAppearancesMapToEffectiveColorSchemes() {
        XCTAssertEqual(AppAppearance.dark.preferredColorScheme, .dark)
        XCTAssertEqual(AppAppearance.light.preferredColorScheme, .light)
        XCTAssertNil(AppAppearance.system.preferredColorScheme)
    }

    @MainActor
    func testUITestResetArgumentClearsStoredSelection() {
        AppAppearancePreferenceStore(defaults: defaults).appearance = .light

        AppAppearancePreferenceStore.resetForUITestingIfRequested(
            arguments: ["--uitest-reset-app-appearance"],
            defaults: defaults
        )

        XCTAssertEqual(
            AppAppearancePreferenceStore(defaults: defaults).appearance,
            .dark
        )
    }
}
