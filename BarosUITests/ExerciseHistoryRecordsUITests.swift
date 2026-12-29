import XCTest

@MainActor
final class ExerciseHistoryRecordsUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testRecordsRevealAndMarkTheirSourceSets() {
        let app = openRecords()
        let heaviest = app.buttons["ExerciseRecord-heaviestRep"]
        let estimate = app.buttons["ExerciseRecord-estimated1RM"]
        XCTAssertTrue(heaviest.waitToExist(timeout: 5))
        XCTAssertTrue(estimate.exists)
        XCTAssertTrue(heaviest.label.hasPrefix("Heaviest Rep, 225 pounds, from 225 pounds for 1 rep, Set 3,"), heaviest.label)
        XCTAssertTrue(estimate.label.hasPrefix("Estimated 1RM, about 245 pounds, from 210 pounds for 5 reps, Set 2,"), estimate.label)
        XCTAssertFalse(app.descendants(matching: .any)["ExerciseRecordEstimateChart"].exists)
        attachScreenshot(named: "Strength records summary", app: app)

        let info = app.buttons["AboutStrengthRecordsButton"]
        info.tap()
        XCTAssertTrue(app.navigationBars["About strength records"].waitToExist(timeout: 3))
        XCTAssertTrue(app.staticTexts["The estimate does not account for effort."].exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Tap a record to see the set")).firstMatch.exists)
        attachScreenshot(named: "Strength records explanation", app: app)
        app.buttons["Done"].tap()

        let values = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "ExerciseHistorySetValue-"))
        let heaviestValue = values.matching(NSPredicate(format: "label CONTAINS %@", "225 pounds, 1 rep")).firstMatch
        let estimateValue = values.matching(NSPredicate(format: "label CONTAINS %@", "210 pounds, 5 reps")).firstMatch
        XCTAssertTrue(estimate.isHittable)
        estimate.tap()
        let deadline = Date().addingTimeInterval(3)
        while !estimateValue.isHittable, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(estimateValue.isHittable)
        attachScreenshot(named: "Revealed estimate source", app: app)
        XCTAssertEqual(heaviestValue.label, "Set 3, 225 pounds, 1 rep, Heaviest Rep")
        XCTAssertEqual(estimateValue.label, "Set 2, 210 pounds, 5 reps, Estimated 1RM")
        XCTAssertEqual(values.count, 6)
        XCTAssertFalse(app.staticTexts["Set 3"].exists, app.debugDescription)
        attachScreenshot(named: "Inline source record glyphs", app: app)
    }

    func testRecordsFarDownALongHistoryAreRevealedAndKeepTheirPlace() {
        for (record, title) in [("estimated1RM", "Estimated 1RM"), ("heaviestRep", "Heaviest Rep")] {
            let app = openRecords(extraArguments: ["--uitest-strength-records-scenario", "long-history"])
            let card = app.buttons["ExerciseRecord-\(record)"]
            XCTAssertTrue(card.waitToExist(timeout: 5))
            let source = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "ExercisePerformanceWorkoutButton-", "\(title) record"
            )).firstMatch

            card.tap()
            var position = CGFloat.nan
            XCTAssertTrue(waitUntil(timeout: 5) {
                guard source.exists, source.isHittable else { return false }
                defer { position = source.frame.midY }
                return source.frame.midY == position
            }, title)
            XCTAssertFalse(card.exists && card.isHittable)
            if record == "estimated1RM" {
                XCTAssertEqual(position, app.frame.midY, accuracy: 150)
            }
            attachScreenshot(named: "Revealed \(title) far down a long history", app: app)
            // The highlight fades 1.6 s after the tap, which must not scroll the list.
            XCTAssertFalse(waitUntil(timeout: 3) { abs(source.frame.midY - position) > 5 }, title)

            source.tap()
            XCTAssertTrue(app.descendants(matching: .any)["WorkoutHistoryHeading"].waitToExist(timeout: 5))
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(waitUntil(timeout: 5) { source.exists && source.isHittable })
            XCTAssertEqual(source.frame.midY, position, accuracy: 5, title)
            app.terminate()
        }
    }

    func testExerciseHistoryDetailPresentsJournalSectionsAndCompleteSetAnnouncements() {
        for appearance in ["dark"] {
            let app = openRecords(extraArguments: ["-Baros.AppAppearance.preference", appearance])

            XCTAssertTrue(app.staticTexts["Records"].exists)

            let sourceWorkout = app.buttons.matching(
                NSPredicate(format: "identifier BEGINSWITH %@", "ExercisePerformanceWorkoutButton-")
            ).firstMatch
            XCTAssertTrue(sourceWorkout.waitToExist(timeout: 3))
            XCTAssertTrue(sourceWorkout.label.contains("Upper Body"))
            XCTAssertTrue(sourceWorkout.label.contains("3 sets"))
            XCTAssertGreaterThanOrEqual(sourceWorkout.frame.height, 44)

            let subtitles = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Heaviest rep"))
            XCTAssertGreaterThanOrEqual(subtitles.count, 1)
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "3 sets")).firstMatch.exists)
            XCTAssertTrue(sourceWorkout.label.contains("record"), sourceWorkout.label)
            attachScreenshot(named: "exercise-no-rpe-\(appearance)", app: app)
            app.terminate()
        }
    }

    func testSparseHistoryAndDoubleBadgesWithLongWorkoutTitle() {
        for scenario in ["same-set", "no-estimate", "empty"] {
            let app = openRecords(extraArguments: ["--uitest-strength-records-scenario", scenario])
            switch scenario {
            case "same-set":
                let value = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "ExerciseHistorySetValue-"))
                    .matching(NSPredicate(format: "label CONTAINS %@", "225 pounds, 5 reps")).firstMatch
                for _ in 0..<5 where !(value.exists && value.isHittable) { app.swipeUp() }
                XCTAssertTrue(value.isHittable)
                XCTAssertTrue(value.label.contains("Heaviest Rep"))
                XCTAssertTrue(value.label.contains("Estimated 1RM"))
                XCTAssertEqual(value.label, "Set 3, 225 pounds, 5 reps, Heaviest Rep, Estimated 1RM")
                XCTAssertFalse(app.staticTexts["Set 3"].exists)
            case "no-estimate":
                XCTAssertTrue(app.staticTexts["No estimate yet"].waitToExist(timeout: 3))
                XCTAssertFalse(app.descendants(matching: .any)["ExerciseRecord-estimated1RM"].exists)
            default:
                XCTAssertTrue(app.staticTexts["No records yet"].waitToExist(timeout: 3))
                XCTAssertFalse(app.descendants(matching: .any)["ExerciseRecord-heaviestRep"].exists)
            }
            attachScreenshot(named: "Strength records \(scenario)", app: app)
            app.terminate()
        }
    }

    func testQuickHistoryMarksRecordsLikeExerciseHistory() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--uitest-in-memory-store", "--uitest-disable-animations",
            "--uitest-force-signed-out-auth", "--uitest-reset-app-appearance",
            "--uitest-skip-first-run-experience", "--uitest-seed-strength-records",
        ]
        app.launch()
        let start = app.buttons["StartWorkoutButton"]
        XCTAssertTrue(start.waitToExist(timeout: 5))
        start.tap()
        app.buttons["UsePastWorkoutButton"].tap()
        let pastWorkout = app.buttons["PastWorkoutButton-0"]
        XCTAssertTrue(pastWorkout.waitToExist(timeout: 3))
        pastWorkout.tap()
        app.buttons["StartFromPastWorkoutConfirmButton"].tap()
        let menu = app.buttons["ExerciseMenuButton-0"]
        XCTAssertTrue(menu.waitToExist(timeout: 5))
        menu.tap()
        app.buttons["ExerciseHistoryButton-0"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["QuickExerciseHistoryHeading"].waitToExist(timeout: 5))

        let values = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "ExerciseHistorySetValue-"
        ))
        XCTAssertEqual(values.count, 6)
        let heaviest = values.matching(NSPredicate(format: "label CONTAINS %@", "225 pounds")).firstMatch
        XCTAssertEqual(heaviest.label, "Set 3, 225 pounds, 1 rep, Heaviest Rep")
        let estimate = values.matching(NSPredicate(format: "label CONTAINS %@", "Estimated 1RM")).firstMatch
        XCTAssertEqual(estimate.label, "Set 2, 210 pounds, 5 reps, Estimated 1RM")
        XCTAssertFalse(app.buttons["AboutStrengthRecordsButton"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["ExerciseRecord-heaviestRep"].exists)
        let workouts = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "ExercisePerformanceWorkoutButton-"
        ))
        XCTAssertEqual(workouts.count, 2)
        XCTAssertTrue(workouts.element(boundBy: 0).label.hasSuffix("3 sets, holds Heaviest Rep record"))
        XCTAssertTrue(workouts.element(boundBy: 1).label.hasSuffix("3 sets, holds Estimated 1RM record"))
    }

    func testLongValuesAndDuplicateOccurrencesPreserveRecordSourceContext() {
        for (unit, size) in [("pounds", "UICTContentSizeCategoryL"), ("kilograms", "UICTContentSizeCategoryXXXL")] {
            let app = openRecords(extraArguments: [
                "--uitest-strength-records-scenario", "review-layout",
                "-UIPreferredContentSizeCategoryName", size,
            ], kilograms: unit == "kilograms")
            let record = app.descendants(matching: .any)["ExerciseRecord-heaviestRep"]
            XCTAssertTrue(record.waitToExist(timeout: 5))
            XCTAssertTrue(record.label.contains("Set 2,"))
            XCTAssertTrue(record.label.contains("2025"))
            let estimate = app.descendants(matching: .any)["ExerciseRecord-estimated1RM"]
            XCTAssertEqual(record.frame.width, estimate.frame.width, accuracy: 1)
            XCTAssertGreaterThanOrEqual(estimate.frame.minY, record.frame.maxY - 1)
            attachScreenshot(named: "review-record-source-\(unit)", app: app)

            let values = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH %@", "ExerciseHistorySetValue-"
            ))
            let longValue = values.matching(NSPredicate(format: "label CONTAINS %@", "1000 reps")).firstMatch
            for _ in 0..<8 where !(longValue.exists && longValue.isHittable) { app.swipeUp() }
            XCTAssertTrue(longValue.isHittable)
            XCTAssertTrue(longValue.label.hasPrefix("Set 2,"))
            XCTAssertTrue(longValue.label.contains(unit))
            XCTAssertGreaterThanOrEqual(longValue.frame.minX, 32)
            XCTAssertLessThanOrEqual(longValue.frame.maxX, app.frame.maxX - 32)
            attachScreenshot(named: "review-long-values-\(unit)", app: app)

            let secondNote = app.staticTexts["Second occurrence note"]
            for _ in 0..<8 where !(secondNote.exists && secondNote.isHittable) { app.swipeUp() }
            XCTAssertTrue(secondNote.isHittable)
            XCTAssertEqual(values.count, 3)
            attachScreenshot(named: "review-duplicate-occurrences-\(unit)", app: app)
            app.terminate()
        }
    }

    func testRPEFitsAtLargestStandardTextSize() {
        let app = openRecords(extraArguments: [
            "--uitest-strength-records-scenario", "rpe-layout",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL",
        ])
        let values = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "ExerciseHistorySetValue-"
        ))
        for rpe in ["RPE 10", "RPE 9.5"] {
            let row = values.matching(NSPredicate(format: "label CONTAINS %@", rpe)).firstMatch
            for _ in 0..<8 where !(row.exists && row.isHittable) { app.swipeUp() }
            XCTAssertTrue(row.isHittable)
            XCTAssertGreaterThanOrEqual(row.frame.minX, 32)
            XCTAssertLessThanOrEqual(row.frame.maxX, app.frame.maxX - 32)
            XCTAssertLessThan(row.frame.height, 40, "This fixture should keep the value and RPE on one line at XXXL.")
        }
        attachScreenshot(named: "history-rpe-largest-standard-text", app: app)
    }

    func testMaximumValuesWrapAcrossHistoryAtLargestAccessibilitySize() {
        let app = openRecords(extraArguments: [
            "--uitest-strength-records-scenario", "accessibility-limits",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])
        assertMaximumValuesFit(in: app, identifierPrefix: "ExerciseHistorySetValue-", screen: "exercise")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.segmentedControls["HistoryModePicker"].buttons["Workouts"].tap()
        let workout = app.buttons["WorkoutHistoryButton-0"]
        XCTAssertTrue(workout.waitToExist(timeout: 3))
        workout.tap()
        assertMaximumValuesFit(in: app, identifierPrefix: "WorkoutHistorySetSummary-", screen: "workout")
    }

    private func assertMaximumValuesFit(in app: XCUIApplication, identifierPrefix: String, screen: String) {
        let rows = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", identifierPrefix
        ))
        for weight in ["10000 pounds", "9,999.99 pounds"] {
            let row = rows.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", weight, "1000 reps")).firstMatch
            for _ in 0..<12 where !(row.exists && row.isHittable) { app.swipeUp() }
            XCTAssertTrue(row.isHittable)
            XCTAssertGreaterThanOrEqual(row.frame.minX, 32)
            XCTAssertLessThanOrEqual(row.frame.maxX, app.frame.maxX - 32)
            attachScreenshot(named: "\(screen)-maximum-values-\(weight)-accessibility5", app: app)
        }
    }

    private func openRecords(extraArguments: [String] = [], kilograms: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "--uitest-reset-persistent-store", "--uitest-in-memory-store",
            "--uitest-force-signed-out-auth", "--uitest-reset-app-appearance",
            "--uitest-skip-first-run-experience", "--uitest-seed-strength-records",
        ] + extraArguments
        app.launch()
        if kilograms {
            app.tabButton(.settings).tap()
            let units = app.segmentedControls["WeightUnitPicker"]
            app.revealSettingsRow(units)
            units.buttons["Kilograms"].tap()
        }
        let history = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "HistoryTab", "History")).firstMatch
        XCTAssertTrue(history.waitToExist(timeout: 5))
        history.tap()
        app.segmentedControls["HistoryModePicker"].buttons["Exercises"].tap()
        let exercise = app.buttons["ExerciseHistoryButton-0"]
        XCTAssertTrue(exercise.waitToExist(timeout: 3))
        exercise.tap()
        return app
    }

    private func attachScreenshot(named name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
