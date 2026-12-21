import XCTest

final class MarketingScreenshotTests: XCTestCase {
    private let timeout: TimeInterval = 8

    override func setUpWithError() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["BAROS_MARKETING_CAPTURE"] == "1",
            "Marketing capture runs only through the release skill's capture-screens.sh"
        )
        continueAfterFailure = false
    }

    @MainActor
    func testHomeYear() {
        let app = launch()
        let picker = app.segmentedControls["HomeRingPeriodPicker"]
        XCTAssertTrue(picker.waitToExist(timeout: timeout))
        picker.buttons["Year"].tap()
        settle()
        capture("home-year")
    }

    @MainActor
    func testActiveWorkoutResting() {
        let app = launch()
        startTemplate("Push Day", in: app)
        for set in 0..<2 {
            let complete = app.buttons["SetCompletionButton-0-\(set)"]
            XCTAssertTrue(complete.waitToExist(timeout: timeout))
            complete.tap()
        }
        waitForRestTick(app.buttons["RestControlsTimeButton"])
        capture("active-rest")
    }

    @MainActor
    func testTemplates() {
        let app = launch()
        openTemplatePicker(in: app)
        settle()
        capture("templates")
    }

    @MainActor
    func testSuperset() {
        let app = launch()
        startTemplate("Full Body", in: app)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "SupersetLabel").firstMatch
            .waitToExist(timeout: timeout))
        let complete = app.buttons["SetCompletionButton-0-0"]
        XCTAssertTrue(complete.waitToExist(timeout: timeout))
        complete.tap()
        XCTAssertTrue(waitUntil(timeout: timeout) { complete.label == "Mark set incomplete" })
        let partner = app.buttons["SetCompletionButton-1-0"]
        XCTAssertTrue(partner.waitToExist(timeout: timeout))
        partner.tap()
        XCTAssertTrue(waitUntil(timeout: timeout) { partner.label == "Mark set incomplete" })
        waitForRestTick(app.buttons.matching(identifier: "RestTimerBadge").firstMatch)
        capture("superset")
    }

    // The controls collapse after three seconds. Capture each state after its first tick.
    @MainActor
    private func waitForRestTick(_ timer: XCUIElement) {
        XCTAssertTrue(timer.waitToExist(timeout: timeout))
        let initial = timer.value as? String
        XCTAssertTrue(waitUntil(timeout: timeout) { timer.exists && timer.value as? String != initial })
    }

    @MainActor
    func testStrengthRecords() {
        let app = launch()
        app.tabButton(.history).tap()
        let exercises = app.segmentedControls["HistoryModePicker"].buttons["Exercises"]
        XCTAssertTrue(waitUntil(timeout: timeout) { exercises.exists && exercises.isHittable })
        exercises.tap()
        let squat = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "ExerciseHistoryButton-", "Back Squat"
        )).firstMatch
        XCTAssertTrue(squat.waitToExist(timeout: timeout))
        squat.tap()
        settle()
        capture("strength-records")
    }

    @MainActor
    func testWorkoutDetail() {
        let app = launch()
        app.tabButton(.history).tap()
        let push = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "WorkoutHistoryButton-", "Push Day"
        )).firstMatch
        XCTAssertTrue(push.waitToExist(timeout: timeout))
        push.tap()
        XCTAssertTrue(app.descendants(matching: .any)["WorkoutHistoryHeading"].waitToExist(timeout: timeout))
        settle()
        capture("workout-detail")
    }

    @MainActor
    func testSettings() {
        let app = launch(saveToHealth: true)
        app.tabButton(.settings).tap()
        app.revealSettingsRow(app.switches["SettingsAppleHealthToggle"])
        settle()
        capture("settings")
    }

    @MainActor
    private func launch(saveToHealth: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "--uitest-in-memory-store", "--uitest-force-signed-out-auth", "--uitest-reset-app-appearance",
            "--uitest-reset-home-ring-period", "--uitest-skip-first-run-experience",
            "--uitest-seed-marketing", "--uitest-marketing-capture",
            "--uitest-heart-rate", "132",
            "-Baros.AppleHealth.saveWorkouts", saveToHealth ? "YES" : "NO",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        ]
        app.launch()
        XCTAssertTrue(app.staticTexts["HomeTitle"].waitToExist(timeout: timeout))
        return app
    }

    @MainActor
    private func openTemplatePicker(in app: XCUIApplication) {
        app.buttons["StartWorkoutButton"].tap()
        let useTemplate = app.buttons["UseTemplateButton"]
        XCTAssertTrue(useTemplate.waitToExist(timeout: timeout))
        useTemplate.tap()
        XCTAssertTrue(app.buttons["TemplateRow-Push Day"].waitToExist(timeout: timeout))
    }

    @MainActor
    private func startTemplate(_ name: String, in app: XCUIApplication) {
        openTemplatePicker(in: app)
        app.buttons["TemplateRow-\(name)"].tap()
        let start = app.buttons["StartFromTemplateButton"]
        XCTAssertTrue(start.waitToExist(timeout: timeout))
        start.tap()
        XCTAssertTrue(app.textFields["WorkoutTitle"].waitToExist(timeout: timeout))
    }

    private func settle() {
        Thread.sleep(forTimeInterval: 1.5)
    }

    private func capture(_ shot: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "marketing-\(shot)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
