import XCTest

@MainActor
final class AppUpdateBarUITests: XCTestCase {
    private func app(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-in-memory-store", "--uitest-force-signed-out-auth",
                               "--uitest-skip-first-run-experience", "--uitest-update-available",
                               "--uitest-disable-animations"] + extra
        return app
    }

    func testDismissalPersistsAcrossRelaunch() {
        let app = app(extra: ["--uitest-update-reset"])
        app.launch()
        let dismiss = app.buttons["AppUpdateDismissButton"]
        XCTAssertTrue(dismiss.waitToExist(timeout: 12))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        XCTAssertTrue(waitUntil(timeout: 8) { dismiss.isHittable })
        XCTAssertTrue(app.buttons["AppUpdateButton"].exists)
        dismiss.tap()
        XCTAssertTrue(dismiss.waitToDisappear(timeout: 3))
        app.terminate()
        app.launchArguments.removeAll { $0 == "--uitest-update-reset" }
        app.launch()
        XCTAssertFalse(dismiss.waitForExistence(timeout: 4))
    }

    func testHiddenOutgoingOwnerWorkoutHidesBar() {
        let app = app(extra: [
            "--uitest-update-reset", "--uitest-update-hidden-active-workout",
        ])
        app.launch()
        XCTAssertTrue(app.buttons["StartWorkoutButton"].waitToExist(timeout: 10))
        XCTAssertFalse(app.textFields["WorkoutTitle"].exists)
        XCTAssertFalse(app.buttons["ActiveWorkoutAccessory"].exists)
        XCTAssertFalse(app.buttons["AppUpdateButton"].waitForExistence(timeout: 5))
    }

    func testDeletedHiddenWorkoutDoesNotHideBar() {
        let app = app(extra: [
            "--uitest-update-reset", "--uitest-update-hidden-active-workout",
            "--uitest-update-hidden-workout-deleted",
        ])
        app.launch()
        let dismiss = app.buttons["AppUpdateDismissButton"]
        XCTAssertTrue(dismiss.waitToExist(timeout: 10))
        dismiss.tap()
    }

    func testBarArrivingUnderSheetLeavesSheetOpen() {
        let app = app(extra: ["--uitest-update-reset", "--uitest-update-delayed"])
        app.launch()
        let start = app.buttons["StartWorkoutButton"]
        XCTAssertTrue(start.waitToExist(timeout: 8))
        start.tap()
        let cancel = app.buttons["StartWorkoutCancelButton"]
        XCTAssertTrue(cancel.waitToExist(timeout: 3))
        // The sheet is half height, so the bar behind it is still in the tree.
        XCTAssertTrue(app.buttons["AppUpdateButton"].waitToExist(timeout: 8))
        XCTAssertTrue(cancel.isHittable)
        cancel.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { !cancel.exists && app.buttons["AppUpdateButton"].isHittable })
    }

    func testAccountDeletionHidesBarUntilCloudRequestFinishes() {
        let app = app(extra: [
            "--uitest-update-reset", "--uitest-force-signed-in-auth",
            "--uitest-sync-owner", "issuer|ui_owner", "--uitest-seed-large-active-workout",
            "--uitest-fail-cloud-deletion-once", "--uitest-hold-cloud-deletion",
        ])
        app.launchArguments.removeAll { $0 == "--uitest-force-signed-out-auth" }
        app.launch()
        app.dragActiveWorkoutDown()
        app.buttons["Settings"].tap()
        let deleteRow = app.buttons["SettingsDeleteAccountRow"]
        for _ in 0..<5 where !(deleteRow.exists && deleteRow.isHittable) { app.swipeUp() }
        XCTAssertTrue(deleteRow.isHittable)
        deleteRow.tap()
        let field = app.textFields["DeleteDataConfirmationField"]
        XCTAssertTrue(field.waitToExist(timeout: 3))
        field.tap()
        field.typeText("DELETE")
        app.buttons["DeleteDataConfirmButton"].tap()
        let finish = app.buttons["Finish Workout and Delete Account"]
        XCTAssertTrue(finish.waitToExist(timeout: 3))
        finish.tap()
        XCTAssertTrue(app.staticTexts["HomeTitle"].waitToExist(timeout: 5))
        XCTAssertFalse(app.buttons["ActiveWorkoutAccessory"].exists)
        let release = app.buttons["UITestReleaseCloudDeletionButton"]
        XCTAssertTrue(release.waitToExist(timeout: 5))
        XCTAssertFalse(app.buttons["AppUpdateButton"].waitForExistence(timeout: 2))
        release.tap()
        XCTAssertTrue(app.buttons["AppUpdateButton"].waitToExist(timeout: 10))
        app.buttons["AppUpdateDismissButton"].tap()
    }

    func testOnboardingHidesBar() {
        let app = app(extra: ["--uitest-update-reset", "--uitest-reset-first-run-experience"])
        app.launchArguments.removeAll { $0 == "--uitest-skip-first-run-experience" }
        app.launch()
        XCTAssertFalse(app.buttons["AppUpdateButton"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Continue"].exists)
    }
}
