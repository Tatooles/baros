import XCTest
@testable import BarosCore

final class ActiveWorkoutSetInputTests: XCTestCase {
    func testLivePreviewTracksTypingWithoutConsumingDrafts() {
        var input = ActiveWorkoutSetInput()
        let stored = ActiveWorkoutSetInput.Values(weight: 185, reps: 12)
        XCTAssertNil(input.previewValues(current: stored, weightUnit: .pounds))
        input.update("9", for: .weight, isFocused: true)
        XCTAssertEqual(input.previewValues(current: stored, weightUnit: .pounds), .init(weight: 9, reps: 12))
        input.update("90.", for: .weight, isFocused: true)
        XCTAssertEqual(input.previewValues(current: stored, weightUnit: .pounds), .init(weight: 90, reps: 12))
        XCTAssertEqual(input.text(for: .weight, values: stored, weightUnit: .pounds), "90.")
        XCTAssertEqual(input.commit(current: stored, weightUnit: .pounds),
                       .init(values: .init(weight: 90, reps: 12), shouldPersist: true))
        XCTAssertNil(input.previewValues(current: stored, weightUnit: .pounds))
    }

    func testSuggestionsSkipInvalidSourcesAndPreserveZero() {
        XCTAssertEqual(ActiveWorkoutSetSuggestions.resolve(for: [
            .init(weight: 0, reps: 12),
            .init(weight: -1, reps: 0),
            .init(weight: .infinity, reps: nil),
            .init(weight: nil, reps: nil),
        ], previous: []), [
            .init(weight: nil, reps: nil),
            .init(weight: 0, reps: 12),
            .init(weight: 0, reps: 12),
            .init(weight: 0, reps: 12),
        ])
    }

    func testSuggestionsDoNotReplaceRejectedInputButDoFillDeliberatelyClearedFields() {
        for (weightText, repsText, expected) in [
            ("", "", ActiveWorkoutSetInput.Values(weight: 90, reps: 12)),
            ("invalid", "", .init(weight: nil, reps: 12)),
            ("", "invalid", .init(weight: 90, reps: nil)),
        ] {
            var input = ActiveWorkoutSetInput()
            input.update(weightText, for: .weight, isFocused: true)
            input.update(repsText, for: .reps, isFocused: true)
            let commit = input.commit(current: .init(weight: 100, reps: 8), weightUnit: .pounds)
            XCTAssertEqual(input.preparedValuesForSetAction(
                current: commit.values,
                weightUnit: .pounds,
                completesSet: true,
                isCompleted: false,
                suggestions: .init(weight: 90, reps: 12)
            ), expected)
        }
    }

    func testSuggestionsAreNotAcceptedByClearUncompletionOrCompletedSetRPEEdit() {
        for (completesSet, isCompleted) in [(false, false), (false, true), (true, true)] {
            var input = ActiveWorkoutSetInput()
            XCTAssertEqual(input.preparedValuesForSetAction(
                current: .init(weight: 100, reps: nil),
                weightUnit: .pounds,
                completesSet: completesSet,
                isCompleted: isCompleted,
                suggestions: .init(weight: 90, reps: 12)
            ), .init(weight: 100, reps: nil))
        }
    }

    func testSuggestionDisplayConvertsUnitsButAcceptanceKeepsCanonicalWeight() {
        var input = ActiveWorkoutSetInput()
        let empty = ActiveWorkoutSetInput.Values(weight: nil, reps: nil)
        let suggestions = ActiveWorkoutSetInput.Values(weight: 220.462262185, reps: 12)
        XCTAssertEqual(input.suggestionText(
            for: .weight, current: empty, suggestions: suggestions, weightUnit: .kilograms
        ), "100")
        XCTAssertNil(input.suggestionText(
            for: .weight, current: .init(weight: 0, reps: nil),
            suggestions: suggestions, weightUnit: .kilograms
        ))
        XCTAssertEqual(input.preparedValuesForSetAction(
            current: empty,
            weightUnit: .kilograms,
            completesSet: true,
            isCompleted: false,
            suggestions: suggestions
        ), suggestions)
    }

    func testSuggestionDisplayDoesNotAcceptValuesAndStaysHiddenForDraftsOrRejections() {
        var input = ActiveWorkoutSetInput()
        let empty = ActiveWorkoutSetInput.Values(weight: nil, reps: nil)
        let suggestions = ActiveWorkoutSetInput.Values(weight: 90, reps: 12)
        XCTAssertEqual(input.suggestionText(
            for: .weight, current: empty, suggestions: suggestions, weightUnit: .pounds
        ), "90")
        XCTAssertEqual(input.text(for: .weight, values: empty, weightUnit: .pounds), "")
        XCTAssertEqual(input.commit(current: empty, weightUnit: .pounds),
                       .init(values: empty, shouldPersist: false))

        input.update("", for: .weight, isFocused: true)
        XCTAssertNil(input.suggestionText(
            for: .weight, current: empty, suggestions: suggestions, weightUnit: .pounds
        ))
        input.update("invalid", for: .weight, isFocused: true)
        _ = input.commit(current: empty, weightUnit: .pounds)
        XCTAssertNil(input.suggestionText(
            for: .weight, current: empty, suggestions: suggestions, weightUnit: .pounds
        ))
        XCTAssertEqual(input.suggestionText(
            for: .reps, current: empty, suggestions: suggestions, weightUnit: .pounds
        ), "12")
    }

    func testUntouchedSetsSuggestLastTimeAndExtraSetsRepeatTheLastOne() {
        XCTAssertEqual(ActiveWorkoutSetSuggestions.resolve(
            for: [.init(), .init(), .init()],
            previous: [.init(weight: 135, reps: 10), .init(weight: 10_001, reps: 8)]
        ), [
            .init(weight: 135, reps: 10),
            .init(weight: nil, reps: 8),
            .init(weight: nil, reps: 8),
        ])
    }

    func testChangingASetCarriesOnlyThroughTheSetsThatRepeatedItLastTime() {
        func weights(_ entered: [Double?], lastTime: [Double?]) -> [Double?] {
            ActiveWorkoutSetSuggestions.resolve(
                for: entered.map { .init(weight: $0) },
                previous: lastTime.map { .init(weight: $0, reps: 5) }
            ).map(\.weight)
        }
        let straight: [Double?] = [265, 265, 265], ramp: [Double?] = [135, 185, 225]
        XCTAssertEqual(weights([265, nil, nil, nil], lastTime: straight), [265, 265, 265, 265])
        XCTAssertEqual(weights([275, nil, nil, nil], lastTime: straight), [265, 275, 275, 275])
        XCTAssertEqual(weights([nil, 255, nil, nil], lastTime: straight), [265, 265, 255, 255])
        XCTAssertEqual(weights([145, nil, nil, nil], lastTime: ramp), [135, 185, 225, 225])
        XCTAssertEqual(weights([145, nil, 235, nil], lastTime: ramp), [135, 185, 225, 235])
        XCTAssertEqual(weights([25, nil], lastTime: [nil, nil]), [nil, 25], "Added weight carries down")
        XCTAssertEqual(weights([nil, nil], lastTime: [25, nil]), [25, nil], "An unweighted set stays unweighted")
    }

    func testASetWithNothingRecordedLastTimeCopiesTheSetAbove() {
        XCTAssertEqual(ActiveWorkoutSetSuggestions.resolve(
            for: [.init(weight: 145), .init(), .init()],
            previous: [.init(weight: 135, reps: 5), .init(weight: nil, reps: nil), .init(weight: 135, reps: 3)]
        ), [
            .init(weight: 135, reps: 5),
            .init(weight: 145, reps: 5),
            .init(weight: 145, reps: 3),
        ])
    }

    func testLastTimeShowsOnlyWhereTheFieldShowsAnotherNumber() {
        let previous = PreviousSetPerformance(weight: 265, reps: 5)
        let same = ActiveWorkoutSetInput.Values(weight: 265, reps: 5)
        var input = ActiveWorkoutSetInput()
        func lastTime(
            _ field: ActiveWorkoutSetInput.Field, current: ActiveWorkoutSetInput.Values = .init(),
            suggestions: ActiveWorkoutSetInput.Values, unit: MeasurementUnit = .pounds
        ) -> String? {
            input.lastTimeText(for: field, current: current, suggestions: suggestions,
                               previous: previous, weightUnit: unit)
        }
        XCTAssertNil(lastTime(.weight, suggestions: same))
        XCTAssertNil(lastTime(.weight, current: same, suggestions: .init()))
        XCTAssertEqual(lastTime(.weight, suggestions: .init(weight: 275, reps: 5)), "265")
        XCTAssertNil(lastTime(.reps, suggestions: .init(weight: 275, reps: 5)))
        XCTAssertEqual(lastTime(.reps, current: .init(weight: 265, reps: 4), suggestions: .init()), "5")

        input.update("275", for: .weight, isFocused: true)
        XCTAssertEqual(lastTime(.weight, suggestions: same), "265", "Shows while typing")
        input.update("120.2", for: .weight, isFocused: true)
        XCTAssertNil(lastTime(.weight, suggestions: same, unit: .kilograms), "Compares the numbers shown")
        input.update("", for: .weight, isFocused: true)
        XCTAssertEqual(lastTime(.weight, suggestions: same), "265", "Stays readable after clearing the field")
    }

    func testNothingShowsForAValueLastTimeDidNotHave() {
        XCTAssertNil(ActiveWorkoutSetInput().lastTimeText(
            for: .weight, current: .init(weight: 25, reps: 8), suggestions: .init(),
            previous: .init(weight: nil, reps: 8), weightUnit: .pounds
        ))
    }

    func testCompletionKeepsTypedValuesOverSuggestions() {
        var input = ActiveWorkoutSetInput()
        input.update("100", for: .weight, isFocused: true)
        XCTAssertEqual(input.preparedValuesForSetAction(
            current: .init(weight: nil, reps: nil),
            weightUnit: .pounds,
            completesSet: true,
            isCompleted: false,
            suggestions: .init(weight: 90, reps: 12)
        ), .init(weight: 100, reps: 12))
    }

    func testSuggestionsUseNearestEarlierActualValueIndependentlyForEachField() {
        let suggestions = ActiveWorkoutSetSuggestions.resolve(for: [
            .init(weight: 90, reps: 12),
            .init(weight: nil, reps: nil),
            .init(weight: nil, reps: 10),
            .init(weight: 100, reps: nil),
            .init(weight: nil, reps: nil),
        ], previous: [])

        XCTAssertEqual(suggestions, [
            .init(weight: nil, reps: nil),
            .init(weight: 90, reps: 12),
            .init(weight: 90, reps: 12),
            .init(weight: 90, reps: 10),
            .init(weight: 100, reps: 10),
        ])
    }

    func testReturnsOnlyMissingPreviousValueBeforeCompletion() {
        let input = ActiveWorkoutSetInput()
        let suggestions = ActiveWorkoutSetInput.Values(weight: 185, reps: 5)

        XCTAssertEqual(
            input.suggestionFillBeforeCompletion(
                isCompleted: false,
                values: .init(weight: 200, reps: nil),
                suggestions: suggestions
            ),
            .init(weight: nil, reps: 5)
        )
        XCTAssertEqual(
            input.suggestionFillBeforeCompletion(
                isCompleted: false,
                values: .init(weight: nil, reps: 8),
                suggestions: suggestions
            ),
            .init(weight: 185, reps: nil)
        )
    }

    func testPreparingRPECompletionKeepsTypedValuesAndFillsRemainingPreviousValue() {
        var input = ActiveWorkoutSetInput()
        input.update("200", for: .weight, isFocused: true)

        let values = input.preparedValuesForSetAction(
            current: .init(weight: 185, reps: nil),
            weightUnit: .pounds,
            completesSet: true,
            isCompleted: false,
            suggestions: .init(weight: 175, reps: 5)
        )

        XCTAssertEqual(values, .init(weight: 200, reps: 5))
    }

    func testPreparingCompletionFillsClearedFieldsButKeepsInvalidFieldsMissing() {
        for (weightText, repsText, expected) in [
            ("", "", ActiveWorkoutSetInput.Values(weight: 175, reps: 5)),
            ("invalid", "", .init(weight: nil, reps: 5)),
            ("", "invalid", .init(weight: 175, reps: nil)),
            ("invalid", "invalid", .init(weight: nil, reps: nil)),
            ("200", "8", .init(weight: 200, reps: 8)),
        ] {
            var input = ActiveWorkoutSetInput()
            input.update(weightText, for: .weight, isFocused: true)
            input.update(repsText, for: .reps, isFocused: true)

            let values = input.preparedValuesForSetAction(
                current: .init(weight: 200, reps: 8),
                weightUnit: .pounds,
                completesSet: true,
                isCompleted: false,
                suggestions: .init(weight: 175, reps: 5)
            )

            XCTAssertEqual(values, expected, "Inputs: \(weightText), \(repsText)")
            XCTAssertFalse(input.commit(current: values, weightUnit: .pounds).shouldPersist)
        }
    }

    func testPreparingUncheckCommitsClearedAndTypedFieldsWithoutPreviousFill() {
        var input = ActiveWorkoutSetInput()
        input.update("", for: .weight, isFocused: true)
        input.update("8", for: .reps, isFocused: true)

        let values = input.preparedValuesForSetAction(
            current: .init(weight: 200, reps: 5),
            weightUnit: .pounds,
            completesSet: false,
            isCompleted: true,
            suggestions: .init(weight: 175, reps: 6)
        )

        XCTAssertEqual(values, .init(weight: nil, reps: 8))
        XCTAssertFalse(input.commit(current: values, weightUnit: .pounds).shouldPersist)
    }

    func testPreparingCompletedSetRPEEditDoesNotFillClearedFields() {
        var input = ActiveWorkoutSetInput()
        input.update("", for: .reps, isFocused: true)

        let values = input.preparedValuesForSetAction(
            current: .init(weight: 200, reps: 5),
            weightUnit: .pounds,
            completesSet: true,
            isCompleted: true,
            suggestions: .init(weight: 175, reps: 6)
        )

        XCTAssertEqual(values, .init(weight: 200, reps: nil))
    }

    func testPreparingCompletionConvertsTypedKilogramsAndKeepsPreviousWeightCanonical() throws {
        var input = ActiveWorkoutSetInput()
        input.update("100", for: .weight, isFocused: true)
        let typedValues = input.preparedValuesForSetAction(
            current: .init(weight: nil, reps: nil),
            weightUnit: .kilograms,
            completesSet: true,
            isCompleted: false,
            suggestions: .init(weight: 185, reps: 5)
        )
        XCTAssertEqual(try XCTUnwrap(typedValues.weight), 220.462262185, accuracy: 0.000001)
        XCTAssertEqual(typedValues.reps, 5)
        XCTAssertFalse(input.commit(current: typedValues, weightUnit: .kilograms).shouldPersist)

        var emptyInput = ActiveWorkoutSetInput()
        let previousValues = emptyInput.preparedValuesForSetAction(
            current: .init(weight: nil, reps: nil),
            weightUnit: .kilograms,
            completesSet: true,
            isCompleted: false,
            suggestions: .init(weight: 185, reps: 5)
        )
        XCTAssertEqual(previousValues, .init(weight: 185, reps: 5))
    }

    func testDoesNotReturnPreviousFillWithoutPreviousOrAfterCompletion() {
        let input = ActiveWorkoutSetInput()

        XCTAssertNil(input.suggestionFillBeforeCompletion(
            isCompleted: false,
            values: .init(weight: nil, reps: nil),
            suggestions: .init()
        ))
        XCTAssertNil(input.suggestionFillBeforeCompletion(
            isCompleted: true,
            values: .init(weight: nil, reps: nil),
            suggestions: .init(weight: 185, reps: 5)
        ))
    }

    func testRejectedWeightStillBlocksPreviousFillAfterEditingEnds() {
        var input = ActiveWorkoutSetInput()
        input.update("10001", for: .weight, isFocused: true)

        let commit = input.commit(
            current: .init(weight: nil, reps: 5),
            weightUnit: .pounds
        )

        XCTAssertEqual(commit.values, .init(weight: nil, reps: 5))
        XCTAssertFalse(commit.shouldPersist)
        XCTAssertNil(input.suggestionFillBeforeCompletion(
            isCompleted: false,
            values: commit.values,
            suggestions: .init(weight: 185, reps: 5)
        ))
    }

    func testRejectedWeightDoesNotSuppressPreviousRepsFill() {
        var input = ActiveWorkoutSetInput()
        input.update("10001", for: .weight, isFocused: true)

        let commit = input.commit(
            current: .init(weight: nil, reps: nil),
            weightUnit: .pounds
        )

        XCTAssertEqual(
            input.suggestionFillBeforeCompletion(
                isCompleted: false,
                values: commit.values,
                suggestions: .init(weight: 185, reps: 5)
            ),
            .init(weight: nil, reps: 5)
        )
    }

    func testRejectedRepsStillBlocksPreviousFillAfterEditingEnds() {
        var input = ActiveWorkoutSetInput()
        input.update("1001", for: .reps, isFocused: true)

        let commit = input.commit(
            current: .init(weight: 185, reps: nil),
            weightUnit: .pounds
        )

        XCTAssertEqual(commit.values, .init(weight: 185, reps: nil))
        XCTAssertFalse(commit.shouldPersist)
        XCTAssertNil(input.suggestionFillBeforeCompletion(
            isCompleted: false,
            values: commit.values,
            suggestions: .init(weight: 185, reps: 5)
        ))
    }

    func testRejectedRepsDoesNotSuppressPreviousWeightFill() {
        var input = ActiveWorkoutSetInput()
        input.update("1001", for: .reps, isFocused: true)

        let commit = input.commit(
            current: .init(weight: nil, reps: nil),
            weightUnit: .pounds
        )

        XCTAssertEqual(
            input.suggestionFillBeforeCompletion(
                isCompleted: false,
                values: commit.values,
                suggestions: .init(weight: 185, reps: 5)
            ),
            .init(weight: 185, reps: nil)
        )
    }

    func testRejectedFieldStaysRejectedWhenPreviousFillIsInvalid() {
        var input = ActiveWorkoutSetInput()
        input.update("10001", for: .weight, isFocused: true)
        _ = input.commit(
            current: .init(weight: nil, reps: 5),
            weightUnit: .pounds
        )

        let invalidFill = ActiveWorkoutSetInput.Values(weight: 10_001, reps: 5)
        input.clearRejectionsSatisfiedByFill(invalidFill)

        XCTAssertNil(input.suggestionFillBeforeCompletion(
            isCompleted: false,
            values: .init(weight: nil, reps: 5),
            suggestions: .init(weight: 185, reps: 5)
        ))
    }

    func testInvalidStoredValuesAreExposedAsMissingInsteadOfDisplayed() {
        var input = ActiveWorkoutSetInput()
        let invalidValues = ActiveWorkoutSetInput.Values(weight: 10_001, reps: 1_001)

        XCTAssertEqual(input.text(for: .weight, values: invalidValues, weightUnit: .pounds), "")
        XCTAssertEqual(input.text(for: .reps, values: invalidValues, weightUnit: .pounds), "")
        XCTAssertEqual(
            input.commit(current: invalidValues, weightUnit: .pounds),
            .init(values: .init(weight: nil, reps: nil), shouldPersist: false)
        )
    }

    func testIgnoresEmptyWriteWhenFieldIsNotFocused() {
        var input = ActiveWorkoutSetInput()
        input.update("", for: .weight, isFocused: false)

        XCTAssertEqual(
            input.commit(current: .init(weight: 185, reps: 5), weightUnit: .pounds),
            .init(values: .init(weight: 185, reps: 5), shouldPersist: false)
        )
    }

    func testHonorsEmptyWriteWhileFieldIsFocused() {
        var input = ActiveWorkoutSetInput()
        input.update("", for: .weight, isFocused: true)

        XCTAssertEqual(
            input.commit(current: .init(weight: 185, reps: 5), weightUnit: .pounds),
            .init(values: .init(weight: nil, reps: 5), shouldPersist: true)
        )
    }

    func testHonorsNonEmptyWriteRegardlessOfFocus() {
        var input = ActiveWorkoutSetInput()
        input.update("200", for: .weight, isFocused: false)

        XCTAssertEqual(
            input.commit(current: .init(weight: 185, reps: 5), weightUnit: .pounds),
            .init(values: .init(weight: 200, reps: 5), shouldPersist: true)
        )
    }

    func testUnchangedDraftEndsEditingWithoutRequestingPersistence() {
        var input = ActiveWorkoutSetInput()
        input.update("185", for: .weight, isFocused: true)

        let commit = input.commit(
            current: .init(weight: 185, reps: 5),
            weightUnit: .pounds
        )

        XCTAssertEqual(
            commit,
            .init(values: .init(weight: 185, reps: 5), shouldPersist: false)
        )
        XCTAssertEqual(
            input.text(
                for: .weight,
                values: commit.values,
                weightUnit: .pounds
            ),
            "185"
        )
    }

    @MainActor
    func testRegisteredSetPreparationReturnsValuesWithoutCommitting() {
        let field = WorkoutField.setReps(UUID())
        let registry = ActiveSetInputRegistry()
        var commitCount = 0
        _ = registry.register(
            fields: [field],
            commit: { commitCount += 1 },
            prepareForRPESelection: { completesSet in
                XCTAssertTrue(completesSet)
                return .init(weight: 200, reps: 5)
            }
        )

        let values = registry.prepareSetValues(for: field, completesSet: true)

        XCTAssertEqual(values, .init(weight: 200, reps: 5))
        XCTAssertEqual(commitCount, 0)
    }

    @MainActor
    func testUpdateRegistrationReplacesPreparationForAllRegisteredFields() {
        let setID = UUID()
        let fields = [
            WorkoutField.setWeight(setID),
            WorkoutField.setReps(setID),
        ]
        let registry = ActiveSetInputRegistry()
        let registrationID = registry.register(
            fields: fields,
            commit: {},
            prepareForRPESelection: { _ in .init(weight: nil, reps: nil) }
        )

        registry.updateRegistration(
            registrationID,
            commit: {},
            prepareForRPESelection: { _ in .init(weight: 185, reps: 5) }
        )

        for field in fields {
            XCTAssertEqual(
                registry.prepareSetValues(for: field, completesSet: true),
                .init(weight: 185, reps: 5)
            )
        }
    }
    @MainActor
    func testReplacedRegistrationCannotOverwriteOrRemoveNewFieldOwner() {
        let setID = UUID()
        let weight = WorkoutField.setWeight(setID)
        let reps = WorkoutField.setReps(setID)
        let registry = ActiveSetInputRegistry()
        var commits: [String] = []
        let original = registry.register(fields: [weight, reps], commit: { commits.append("original") })
        let replacement = registry.register(fields: [weight], commit: { commits.append("replacement") })

        registry.updateRegistration(original, commit: { commits.append("updated") }, prepareForRPESelection: nil)
        registry.commit(weight)
        registry.commit(reps)
        XCTAssertEqual(commits, ["replacement", "updated"])

        registry.unregister(original)
        registry.commit(reps)
        registry.commit(weight)
        XCTAssertEqual(commits, ["replacement", "updated", "replacement"])

        registry.unregister(replacement)
        registry.updateRegistration(replacement, commit: { XCTFail("Removed registration was revived") }, prepareForRPESelection: nil)
        registry.commit(weight)
        XCTAssertNil(registry.prepareSetValues(for: weight, completesSet: true))
    }

}
