import Foundation

public enum ActiveWorkoutSetSuggestions {
    /// What completing each set records for a field left empty. A set keeps its own
    /// number from last time where last time changed from the set above, as in a ramp.
    /// Where it repeated the set above, or didn't exist, it copies the set above.
    public static func resolve(
        for orderedValues: [ActiveWorkoutSetInput.Values],
        previous: [PreviousSetPerformance]
    ) -> [ActiveWorkoutSetInput.Values] {
        var lastTime = ActiveWorkoutSetInput.Values()
        var above = ActiveWorkoutSetInput.Values()
        return orderedValues.enumerated().map { index, values in
            let recorded = previous.indices.contains(index)
                ? ActiveWorkoutSetInput.Values(previous[index]).validated : .init()
            let next = recorded == .init() ? lastTime : recorded
            let suggestion = ActiveWorkoutSetInput.Values(
                weight: next.weight == lastTime.weight ? above.weight : next.weight,
                reps: next.reps == lastTime.reps ? above.reps : next.reps,
                durationSeconds: next.durationSeconds == lastTime.durationSeconds
                    ? above.durationSeconds : next.durationSeconds
            )
            let entered = values.validated
            lastTime = next
            above = ActiveWorkoutSetInput.Values(
                weight: entered.weight ?? suggestion.weight,
                reps: entered.reps ?? suggestion.reps,
                durationSeconds: entered.durationSeconds ?? suggestion.durationSeconds
            )
            return suggestion
        }
    }
}

public struct ActiveWorkoutSetInput {
    public enum Field {
        case weight
        case reps
        case duration
    }

    public struct Values: Equatable {
        var weight: Double?
        var reps: Int?
        var durationSeconds: Int?

        public init(weight: Double? = nil, reps: Int? = nil, durationSeconds: Int? = nil) {
            self.weight = weight
            self.reps = reps
            self.durationSeconds = durationSeconds
        }

        public init(_ set: LoggedSet) {
            self.init(weight: set.weight, reps: set.reps, durationSeconds: set.durationSeconds)
        }

        init(_ previous: PreviousSetPerformance) {
            self.init(weight: previous.weight, reps: previous.reps, durationSeconds: previous.durationSeconds)
        }

        public func settingDuration(_ seconds: Int?) -> Values {
            var values = validated
            values.durationSeconds = WorkoutNumericInputPolicy.validatedDuration(seconds)
            return values
        }

        public func timePickerStart(suggestions: Values) -> Int {
            WorkoutNumericInputPolicy.validatedDuration(durationSeconds)
                ?? WorkoutNumericInputPolicy.validatedDuration(suggestions.durationSeconds)
                ?? 0
        }

        var validated: Values {
            Values(
                weight: WorkoutNumericInputPolicy.validatedWeight(weight),
                reps: WorkoutNumericInputPolicy.validatedReps(reps),
                durationSeconds: WorkoutNumericInputPolicy.validatedDuration(durationSeconds)
            )
        }

        func write(to set: LoggedSet) {
            set.weight = weight
            set.reps = reps
            if durationSeconds != nil, set.durationSeconds != durationSeconds { set.knowsDuration = true }
            set.durationSeconds = durationSeconds
        }
    }

    public struct Commit: Equatable {
        public let values: Values
        public let shouldPersist: Bool
    }

    private var weightInput = WorkoutNumberInputText()
    private var repsInput = WorkoutNumberInputText()
    private var rejectedWeight = false
    private var rejectedReps = false

    public init() {}

    public mutating func update(_ text: String, for field: Field, isFocused: Bool) {
        switch field {
        case .weight:
            weightInput.updateDraft(text, isFocused: isFocused)
        case .reps:
            repsInput.updateDraft(text, isFocused: isFocused)
        case .duration:
            break
        }
    }

    public func text(for field: Field, values: Values, weightUnit: MeasurementUnit) -> String {
        switch field {
        case .weight:
            let validWeight = WorkoutNumericInputPolicy.validatedWeight(values.weight)
            let displayWeight = weightUnit.displayWeight(fromCanonicalPounds: validWeight)
            return weightInput.displayText(for: displayWeight)
        case .reps:
            let validReps = WorkoutNumericInputPolicy.validatedReps(values.reps)
            return repsInput.displayText(fallback: validReps.map(String.init) ?? "")
        case .duration:
            let validDuration = WorkoutNumericInputPolicy.validatedDuration(values.durationSeconds)
            return validDuration.map(WorkoutFormatters.setDuration) ?? ""
        }
    }

    public func suggestionText(
        for field: Field,
        current: Values,
        suggestions: Values,
        weightUnit: MeasurementUnit
    ) -> String? {
        switch field {
        case .weight:
            guard weightInput.draftText == nil, !rejectedWeight,
                  WorkoutNumericInputPolicy.validatedWeight(current.weight) == nil
            else { return nil }
        case .reps:
            guard repsInput.draftText == nil, !rejectedReps,
                  WorkoutNumericInputPolicy.validatedReps(current.reps) == nil
            else { return nil }
        case .duration:
            guard WorkoutNumericInputPolicy.validatedDuration(current.durationSeconds) == nil
            else { return nil }
        }
        return Self.valueText(for: field, in: suggestions, weightUnit: weightUnit)
    }

    /// Last time's number for a field that now shows something else.
    public func lastTimeText(
        for field: Field,
        current: Values,
        suggestions: Values,
        previous: PreviousSetPerformance,
        weightUnit: MeasurementUnit
    ) -> String? {
        let entered = previewValues(current: current, weightUnit: weightUnit) ?? current
        let shown = Self.valueText(for: field, in: entered, weightUnit: weightUnit)
            ?? suggestionText(for: field, current: current, suggestions: suggestions, weightUnit: weightUnit)
        let lastTime = Self.valueText(for: field, in: Values(previous), weightUnit: weightUnit)
        return lastTime == shown ? nil : lastTime
    }

    private static func valueText(for field: Field, in values: Values, weightUnit: MeasurementUnit) -> String? {
        switch field {
        case .weight:
            let weight = WorkoutNumericInputPolicy.validatedWeight(values.weight)
            return weightUnit.displayWeight(fromCanonicalPounds: weight).map(WorkoutFormatters.number)
        case .reps:
            return WorkoutNumericInputPolicy.validatedReps(values.reps).map(String.init)
        case .duration:
            return WorkoutNumericInputPolicy.validatedDuration(values.durationSeconds)
                .map(WorkoutFormatters.setDuration)
        }
    }

    public func previewValues(current: Values, weightUnit: MeasurementUnit) -> Values? {
        guard hasDraft else { return nil }
        var preview = self
        return preview.commit(current: current, weightUnit: weightUnit).values
    }

    private var hasDraft: Bool {
        weightInput.draftText != nil || repsInput.draftText != nil
    }

    public mutating func commit(current: Values, weightUnit: MeasurementUnit) -> Commit {
        let storedValues = current.validated

        guard hasDraft else {
            return Commit(values: storedValues, shouldPersist: false)
        }

        let weight: Double?
        if let weightDraft = weightInput.draftText {
            weight = WorkoutNumericInputPolicy.parseWeight(weightDraft, unit: weightUnit)
            rejectedWeight = !weightDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && weight == nil
        } else {
            weight = WorkoutNumericInputPolicy.validatedWeight(current.weight)
        }

        let reps: Int?
        if let repsDraft = repsInput.draftText {
            reps = WorkoutNumericInputPolicy.parseReps(repsDraft)
            rejectedReps = !repsDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && reps == nil
        } else {
            reps = WorkoutNumericInputPolicy.validatedReps(current.reps)
        }

        weightInput.endEditing()
        repsInput.endEditing()

        let values = Values(weight: weight, reps: reps, durationSeconds: storedValues.durationSeconds)
        return Commit(values: values, shouldPersist: values != storedValues)
    }

    public mutating func preparedValuesForSetAction(
        current: Values,
        weightUnit: MeasurementUnit,
        completesSet: Bool,
        isCompleted: Bool,
        suggestions: Values
    ) -> Values {
        let committedValues = commit(current: current, weightUnit: weightUnit).values
        guard completesSet,
              let fill = suggestionFillBeforeCompletion(
                isCompleted: isCompleted,
                values: committedValues,
                suggestions: suggestions
              )
        else { return committedValues }

        let preparedValues = Values(
            weight: committedValues.weight ?? fill.weight,
            reps: committedValues.reps ?? fill.reps,
            durationSeconds: committedValues.durationSeconds ?? fill.durationSeconds
        )
        clearRejectionsSatisfiedByFill(preparedValues)
        return preparedValues
    }

    func suggestionFillBeforeCompletion(
        isCompleted: Bool,
        values: Values,
        suggestions: Values
    ) -> Values? {
        guard !isCompleted else { return nil }

        let weight = !rejectedWeight
            && WorkoutNumericInputPolicy.validatedWeight(values.weight) == nil
            ? WorkoutNumericInputPolicy.validatedWeight(suggestions.weight)
            : nil
        let reps = !rejectedReps
            && WorkoutNumericInputPolicy.validatedReps(values.reps) == nil
            ? WorkoutNumericInputPolicy.validatedReps(suggestions.reps)
            : nil
        let duration = WorkoutNumericInputPolicy.validatedDuration(values.durationSeconds) == nil
            ? WorkoutNumericInputPolicy.validatedDuration(suggestions.durationSeconds)
            : nil

        guard weight != nil || reps != nil || duration != nil else { return nil }
        return Values(weight: weight, reps: reps, durationSeconds: duration)
    }

    mutating func clearRejectionsSatisfiedByFill(_ values: Values) {
        if WorkoutNumericInputPolicy.validatedWeight(values.weight) != nil {
            rejectedWeight = false
        }
        if WorkoutNumericInputPolicy.validatedReps(values.reps) != nil {
            rejectedReps = false
        }
    }
}

@MainActor
public final class ActiveSetInputRegistry {
    public init() {}

    private struct Registration {
        var fields: Set<WorkoutField>
        var commit: () -> Void
        var prepareForRPESelection: ((Bool) -> ActiveWorkoutSetInput.Values)?
    }

    private var registrations: [UUID: Registration] = [:]
    private var registrationIDs: [WorkoutField: UUID] = [:]

    @discardableResult
    public func register(
        fields: [WorkoutField],
        commit: @escaping () -> Void,
        prepareForRPESelection: ((Bool) -> ActiveWorkoutSetInput.Values)? = nil
    ) -> UUID {
        let id = UUID()
        guard !fields.isEmpty else { return id }
        for field in fields {
            if let previousID = registrationIDs[field] {
                registrations[previousID]?.fields.remove(field)
                if registrations[previousID]?.fields.isEmpty == true {
                    registrations.removeValue(forKey: previousID)
                }
            }
            registrationIDs[field] = id
        }
        registrations[id] = Registration(
            fields: Set(fields),
            commit: commit,
            prepareForRPESelection: prepareForRPESelection
        )
        return id
    }

    public func commit(_ field: WorkoutField?) {
        guard let field, let id = registrationIDs[field] else { return }
        registrations[id]?.commit()
    }

    public func prepareSetValues(
        for field: WorkoutField?,
        completesSet: Bool
    ) -> ActiveWorkoutSetInput.Values? {
        guard let field, let id = registrationIDs[field] else { return nil }
        return registrations[id]?.prepareForRPESelection?(completesSet)
    }

    public func updateRegistration(
        _ id: UUID,
        commit: @escaping () -> Void,
        prepareForRPESelection: ((Bool) -> ActiveWorkoutSetInput.Values)?
    ) {
        guard var registration = registrations[id] else { return }
        registration.commit = commit
        registration.prepareForRPESelection = prepareForRPESelection
        registrations[id] = registration
    }

    public func unregister(_ id: UUID) {
        guard let registration = registrations.removeValue(forKey: id) else { return }
        for field in registration.fields {
            registrationIDs.removeValue(forKey: field)
        }
    }
}
