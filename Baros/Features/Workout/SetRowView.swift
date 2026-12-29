import BarosCore
import SwiftData
import SwiftUI

struct SetRowView: View, @MainActor Equatable {
    @Environment(CurrentOwnerCoordinator.self) private var currentOwnerCoordinator
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let set: LoggedSet
    let setID: UUID
    let weight: Double?
    let reps: Int?
    let durationSeconds: Int?
    let trackingMethod: ExerciseTrackingMethod
    let isCompleted: Bool
    let rpe: Double?
    let exerciseIndex: Int
    let index: Int
    @Bindable var engine: ActiveWorkoutEngine
    let setInputRegistry: ActiveSetInputRegistry
    var focusedField: FocusState<WorkoutField?>.Binding
    let isWeightFocused: Bool
    let isRepsFocused: Bool
    let timeEditingSeconds: Int?
    let weightUnit: MeasurementUnit
    let previous: PreviousSetPerformance?
    let suggestions: ActiveWorkoutSetInput.Values
    let onPreviewChange: (ActiveWorkoutSetInput.Values?) -> Void
    let onEditRPE: (LoggedSet) -> Void
    let onEditTime: (LoggedSet, SetTimeEdit) -> Void
    let onExerciseInteraction: () -> Void
    @State private var showsRemoveError = false
    @State private var hasFailedRemoval = false
    @State private var input = ActiveWorkoutSetInput()
    @State private var commitRegistrationID: UUID?
    @ScaledMetric(relativeTo: .body) private var captionedFieldHeight = 48.0
    @ScaledMetric(relativeTo: .caption2) private var captionLift = 6.0

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.setID == rhs.setID
            && lhs.weight == rhs.weight
            && lhs.reps == rhs.reps
            && lhs.durationSeconds == rhs.durationSeconds
            && lhs.trackingMethod == rhs.trackingMethod
            && lhs.isCompleted == rhs.isCompleted
            && lhs.rpe == rhs.rpe
            && lhs.index == rhs.index
            && lhs.exerciseIndex == rhs.exerciseIndex
            && lhs.weightUnit == rhs.weightUnit
            && lhs.previous == rhs.previous
            && lhs.suggestions == rhs.suggestions
            && lhs.isWeightFocused == rhs.isWeightFocused
            && lhs.isRepsFocused == rhs.isRepsFocused
            && lhs.timeEditingSeconds == rhs.timeEditingSeconds
    }

    var body: some View {
        SwipeToDeleteRow(
            deleteAccessibilityLabel: "Remove set",
            deleteAccessibilityIdentifier: "DeleteSetButton-\(exerciseIndex)-\(index)"
        ) {
            setInputRegistry.commit(focusedField.wrappedValue)
            guard !engine.hasPendingSetSave else { return }
            removeSet()
        } content: {
            rowContent
        }
        .alert("Couldn’t remove set", isPresented: $showsRemoveError) {
            Button("Retry") { removeSet() }
            Button("Cancel", role: .cancel) { hasFailedRemoval = false }
        } message: {
            Text("Your set was restored. Try removing it again.")
        }
        .onChange(of: showsRemoveError) { _, isPresented in
            guard !isPresented else { return }
            Task { @MainActor in
                await Task.yield()
                guard hasFailedRemoval else { return }
                showsRemoveError = true
            }
        }
        .sensoryFeedback(trigger: set.isCompleted) { _, isCompleted in
            isCompleted ? .impact(weight: .light) : nil
        }
    }

    private func removeSet() {
        guard !engine.hasPendingSetSave else { return }
        do {
            try engine.removeSet(set, context: modelContext)
            hasFailedRemoval = false
            onExerciseInteraction()
        } catch {
            hasFailedRemoval = true
            showsRemoveError = true
        }
    }

    private var rowContent: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                accessibilityRowContent
            } else {
                standardRowContent
            }
        }
        .background {
            if isSelected {
                let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
                shape.fill(AppTheme.brandAccentMuted.opacity(0.68))
                    .overlay { shape.strokeBorder(AppTheme.brandAccentForeground.opacity(0.55), lineWidth: 1) }
                    .padding(.horizontal, -8)
            }
        }
        .onAppear {
            guard commitRegistrationID == nil else { return }
            commitRegistrationID = setInputRegistry.register(
                fields: ownFields,
                commit: { commitDraftsIfNeeded() },
                prepareForRPESelection: prepareValuesForSetAction
            )
        }
        .onChange(of: suggestions) { _, _ in
            refreshSetInputRegistration()
        }
        .onChange(of: weightUnit) { _, _ in
            publishPreview()
            refreshSetInputRegistration()
        }
        .onChange(of: inputValues) { _, _ in
            publishPreview()
        }
        .onDisappear {
            commitDraftsIfNeeded()
            if let commitRegistrationID {
                setInputRegistry.unregister(commitRegistrationID)
                self.commitRegistrationID = nil
            }
        }
    }

    private var isSelected: Bool { isWeightFocused || isRepsFocused || isTimeEditing }

    private var setNumber: some View {
        let large = dynamicTypeSize.isAccessibilitySize
        return Text(large ? "Set \(index + 1)" : "\(index + 1)")
            .font((large ? Font.headline : .subheadline.weight(.semibold)).monospacedDigit())
            .foregroundStyle(isSelected ? AppTheme.onBrandAccent : (large ? AppTheme.textPrimary : AppTheme.textSecondary))
            .padding(.horizontal, large ? 6 : 0)
            .frame(width: large ? nil : 28)
            .frame(minHeight: large ? 44 : 28)
            .background(isSelected ? AppTheme.brandAccentFill : .clear, in: Capsule())
            .accessibilityLabel("Set \(index + 1)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("SetNumber-\(exerciseIndex)-\(index)")
    }

    private var standardRowContent: some View {
        HStack(spacing: 10) {
            setNumber

            numericField(
                placeholder: weightUnit.fieldPlaceholder,
                suggestion: suggestionText(for: .weight),
                lastTime: lastTimeText(for: .weight),
                text: weightBinding,
                keyboard: .decimalPad,
                focusTarget: .setWeight(set.id),
                isFocused: isWeightFocused,
                identifierPrefix: "SetWeight"
            )

            measureField

            completionButton
        }
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AppTheme.completedSetFill)
                .padding(.horizontal, -8)
                .padding(.vertical, 3)
                .opacity(set.isCompleted && !isSelected ? 1 : 0)
        }
    }

    private var accessibilityRowContent: some View {
        VStack(spacing: 4) {
            HStack(spacing: 12) {
                setNumber

                accessibilityLastTime

                Spacer(minLength: 0)

                completionButton
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("SetAccessibilityTopRow-\(exerciseIndex)-\(index)")

            HStack(alignment: .top, spacing: 12) {
                labeledColumn(
                    label: weightUnit.fieldLabel,
                    labelIdentifier: "SetWeightLabel-\(exerciseIndex)-\(index)"
                ) {
                    numericField(
                        placeholder: weightUnit.fieldPlaceholder,
                        suggestion: suggestionText(for: .weight),
                        lastTime: lastTimeText(for: .weight),
                        text: weightBinding,
                        keyboard: .decimalPad,
                        focusTarget: .setWeight(set.id),
                        isFocused: isWeightFocused,
                        identifierPrefix: "SetWeight"
                    )
                }

                labeledColumn(
                    label: trackingMethod.fieldLabel,
                    labelIdentifier: "\(measureIdentifierPrefix)Label-\(exerciseIndex)-\(index)"
                ) {
                    measureField
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("SetAccessibilityBottomRow-\(exerciseIndex)-\(index)")
        }
    }

    private func labeledColumn<Content: View>(
        label: String,
        labelIdentifier: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
                .accessibilityIdentifier(labelIdentifier)
            content()
        }
    }

    private var completionButton: some View {
        Button {
            completeButtonTapped()
        } label: {
            Image(systemName: set.isCompleted ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(set.isCompleted ? AppTheme.brandAccentFill : AppTheme.textSecondary)
                .symbolEffect(.bounce, value: set.isCompleted)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(set.isCompleted ? "Mark set incomplete" : "Mark set complete")
        .accessibilityIdentifier("SetCompletionButton-\(exerciseIndex)-\(index)")
    }

    private func commitDraftsIfNeeded() {
        guard !engine.hasPendingSetSave, canEditSet else { return }
        var preparedInput = input
        let commit = preparedInput.commit(current: inputValues, weightUnit: weightUnit)
        if commit.shouldPersist {
            do {
                try engine.commitActiveSetDraft(set, values: commit.values, context: modelContext)
            } catch {
            }
        }
        input = preparedInput
        onPreviewChange(nil)
    }

    private var canEditSet: Bool {
        guard !set.isDeleted, let session = set.loggedExercise?.session else { return false }
        return !WorkoutSession.visibleActiveSessions(from: [session],
            ownerTokenIdentifier: currentOwnerCoordinator.localDataOwnerTokenIdentifier).isEmpty
    }

    private func lastTimeText(for field: ActiveWorkoutSetInput.Field) -> String? {
        guard let previous else { return nil }
        var current = inputValues
        if let shown = WorkoutNumericInputPolicy.validatedDuration(timeEditingSeconds) {
            current = current.settingDuration(shown)
        }
        return input.lastTimeText(
            for: field,
            current: current,
            suggestions: set.isCompleted ? .init() : suggestions,
            previous: previous,
            weightUnit: weightUnit
        )
    }

    private var differsFromLastTime: Bool {
        lastTimeText(for: .weight) != nil
            || lastTimeText(for: trackingMethod == .duration ? .duration : .reps) != nil
    }

    @ViewBuilder
    private var accessibilityLastTime: some View {
        if differsFromLastTime, let text = previous?.displayText(weightUnit: weightUnit) {
            Text("Last \(text)")
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityLabel("Last time \(text)")
                .accessibilityIdentifier("SetLastTime-\(exerciseIndex)-\(index)")
        }
    }

    @ViewBuilder
    private func lastTimeCaption(_ text: String?, identifierPrefix: String) -> some View {
        if let text, !dynamicTypeSize.isAccessibilitySize {
            Text("last \(text)")
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 4)
                .padding(.bottom, 7)
                .allowsHitTesting(false)
                .accessibilityLabel("Last time \(text)")
                .accessibilityIdentifier("\(identifierPrefix)Last-\(exerciseIndex)-\(index)")
        }
    }

    private var fieldHeight: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 44 : max(44, captionedFieldHeight)
    }

    /// Moves the number up to make room for the caption without changing the row's height.
    private func numberInsets(hasCaption: Bool) -> EdgeInsets {
        let lift = hasCaption && !dynamicTypeSize.isAccessibilitySize ? captionLift : 0
        return EdgeInsets(top: 8 - lift, leading: 4, bottom: 8 + lift, trailing: 4)
    }

    private var measureIdentifierPrefix: String {
        trackingMethod == .duration ? "SetTime" : "SetReps"
    }

    @ViewBuilder
    private var measureField: some View {
        Group {
            if trackingMethod == .duration {
                timeButton
            } else {
                numericField(
                    placeholder: trackingMethod.fieldLabel,
                    suggestion: suggestionText(for: .reps),
                    lastTime: lastTimeText(for: .reps),
                    text: repsBinding,
                    keyboard: .numberPad,
                    focusTarget: .setReps(set.id),
                    isFocused: isRepsFocused,
                    identifierPrefix: measureIdentifierPrefix
                )
            }
        }
        .overlay(alignment: .topTrailing) {
            rpeBadge
        }
    }

    private var timeButton: some View {
        let seconds = WorkoutNumericInputPolicy.validatedDuration(timeEditingSeconds)
            ?? WorkoutNumericInputPolicy.validatedDuration(durationSeconds)
        let time = seconds.map(WorkoutFormatters.setDuration)
        let suggestion = seconds == nil ? suggestionText(for: .duration) : nil
        let placeholder = trackingMethod.fieldLabel
        let spokenSuggestion = suggestion == nil ? nil : WorkoutFormatters.setDurationAccessibilityDescription(
            inputValues.timePickerStart(suggestions: suggestions)
        )
        let spokenTime = seconds.map(WorkoutFormatters.setDurationAccessibilityDescription)
        let lastTime = lastTimeText(for: .duration)
        return Button {
            editTime()
        } label: {
            timeText(time: time, suggestion: suggestion, placeholder: placeholder)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(numberInsets(hasCaption: lastTime != nil))
                .frame(maxWidth: .infinity, minHeight: fieldHeight)
                .contentShape(
                    RoundedRectangle(cornerRadius: AppTheme.fieldCornerRadius, style: .continuous)
                )
                .background {
                    let well = RoundedRectangle(cornerRadius: 10, style: .continuous)
                    well
                        .fill(isTimeEditing ? AppTheme.brandAccentMuted
                            : (set.isCompleted ? Color.clear : AppTheme.setFieldWell))
                        .overlay {
                            well.strokeBorder(isTimeEditing ? AppTheme.brandFocus : .clear, lineWidth: 1.5)
                        }
                        .padding(.vertical, 4)
                }
                .animation(.easeOut(duration: 0.15), value: isTimeEditing)
                .animation(.easeOut(duration: 0.15), value: lastTime != nil)
        }
        .buttonStyle(.plain)
        .setTimeInput(
            isEditing: isTimeEditing,
            startingSeconds: timeEditingSeconds ?? 0,
            onChange: { onEditTime(set, .change($0)) },
            onEnd: { onEditTime(set, .close) }
        )
        .accessibilityLabel(placeholder)
        .accessibilityValue(spokenSuggestion.map { "Suggested \($0)" } ?? spokenTime ?? "No time")
        .accessibilityHint(suggestion == nil ? "Opens the time wheels."
            : "Complete the set to use this value, or open the time wheels.")
        .accessibilityAddTraits(isTimeEditing ? .isSelected : [])
        .accessibilityIdentifier("\(measureIdentifierPrefix)Field-\(exerciseIndex)-\(index)")
        .overlay(alignment: .bottom) {
            lastTimeCaption(lastTime, identifierPrefix: measureIdentifierPrefix)
        }
    }

    private func timeText(time: String?, suggestion: String?, placeholder: String) -> Text {
        if let value = time ?? suggestion {
            return Text(value)
                .font(.body.weight(.semibold).monospacedDigit())
                .fontDesign(.rounded)
                .foregroundStyle(time == nil ? AppTheme.textSecondary : AppTheme.textPrimary)
        }
        return Text(placeholder)
            .font(.footnote.weight(.medium))
            .foregroundStyle(AppTheme.textSecondary)
    }

    private var isTimeEditing: Bool { timeEditingSeconds != nil }

    private func editTime() {
        guard !engine.hasPendingSetSave, canEditSet else { return }
        onEditTime(set, .open(inputValues.timePickerStart(suggestions: suggestions)))
    }

    @ViewBuilder
    private var rpeBadge: some View {
        if let rpe = WorkoutNumericInputPolicy.validatedRPE(set.rpe) {
            Button {
                if trackingMethod == .duration { editTime() }
                onEditRPE(set)
            } label: {
                Text("@\(WorkoutFormatters.number(rpe))")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(AppTheme.brandAccentForeground)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(AppTheme.brandAccentMuted, in: Capsule())
                    .offset(x: -4, y: 4)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("SetRPEBadge-\(exerciseIndex)-\(index)")
            .accessibilityLabel("RPE \(WorkoutFormatters.number(rpe)), tap to edit")
        }
    }

    private func numericField(
        placeholder: String,
        suggestion: String?,
        lastTime: String?,
        text: Binding<String>,
        keyboard: UIKeyboardType,
        focusTarget: WorkoutField,
        isFocused: Bool,
        identifierPrefix: String
    ) -> some View {
        TextField(placeholder, text: text, prompt: fieldPrompt(placeholder: placeholder, suggestion: suggestion))
            .keyboardType(keyboard)
            .multilineTextAlignment(.center)
            .font(.body.weight(.semibold))
            .fontDesign(.rounded)
            .foregroundStyle(AppTheme.textPrimary)
            .focused(focusedField, equals: focusTarget)
            .padding(numberInsets(hasCaption: lastTime != nil))
            .frame(maxWidth: .infinity, minHeight: fieldHeight)
            .contentShape(
                RoundedRectangle(cornerRadius: AppTheme.fieldCornerRadius, style: .continuous)
            )
            .onTapGesture {
                guard !isFocused else { return }
                focusedField.wrappedValue = focusTarget
            }
            .background {
                let well = RoundedRectangle(cornerRadius: 10, style: .continuous)
                well
                    .fill(isFocused ? AppTheme.brandAccentMuted
                        : (set.isCompleted ? Color.clear : AppTheme.setFieldWell))
                    .overlay {
                        well.strokeBorder(isFocused ? AppTheme.brandFocus : .clear, lineWidth: 1.5)
                    }
                    .padding(.vertical, 4)
            }
            .animation(.easeOut(duration: 0.15), value: isFocused)
            .animation(.easeOut(duration: 0.15), value: lastTime != nil)
            .reportsEditedSetCell(isFocused)
            .accessibilityLabel(placeholder)
            .accessibilityValue(suggestion.map { "Suggested \($0)" }
                ?? (text.wrappedValue.isEmpty ? placeholder : text.wrappedValue))
            .accessibilityHint(suggestion == nil ? "" : "Complete the set or select an RPE to use this value.")
            .accessibilityIdentifier("\(identifierPrefix)Field-\(exerciseIndex)-\(index)")
            .overlay(alignment: .bottom) {
                lastTimeCaption(lastTime, identifierPrefix: identifierPrefix)
            }
    }

    private func fieldPrompt(placeholder: String, suggestion: String?) -> Text {
        if let suggestion {
            return Text(suggestion)
                .foregroundStyle(AppTheme.textSecondary)
        }
        return Text(placeholder)
            .font(.footnote.weight(.medium))
            .foregroundStyle(AppTheme.textSecondary)
    }

    private func suggestionText(for field: ActiveWorkoutSetInput.Field) -> String? {
        guard !set.isCompleted else { return nil }
        return input.suggestionText(
            for: field,
            current: inputValues,
            suggestions: suggestions,
            weightUnit: weightUnit
        )
    }

    private var weightBinding: Binding<String> {
        Binding(
            get: { input.text(for: .weight, values: inputValues, weightUnit: weightUnit) },
            set: { value in
                guard value != input.text(
                    for: .weight,
                    values: inputValues,
                    weightUnit: weightUnit
                ) else { return }
                input.update(
                    value,
                    for: .weight,
                    isFocused: isWeightFocused
                )
                publishPreview()
            }
        )
    }

    private var repsBinding: Binding<String> {
        Binding(
            get: { input.text(for: .reps, values: inputValues, weightUnit: weightUnit) },
            set: { value in
                guard value != input.text(
                    for: .reps,
                    values: inputValues,
                    weightUnit: weightUnit
                ) else { return }
                input.update(
                    value,
                    for: .reps,
                    isFocused: isRepsFocused
                )
                publishPreview()
            }
        )
    }

    private func completeButtonTapped() {
        if let field = focusedField.wrappedValue, !ownFields.contains(field) {
            setInputRegistry.commit(field)
        }
        guard !engine.hasPendingSetSave, canEditSet else { return }
        var preparedValues = prepareValuesForSetAction(completesSet: !set.isCompleted)
        if let shown = WorkoutNumericInputPolicy.validatedDuration(timeEditingSeconds) {
            preparedValues = preparedValues.settingDuration(shown)
        }
        var didToggle = false
        withAnimation(.easeInOut(duration: 0.2)) {
            do {
                try engine.toggleSetCompletion(
                    set,
                    preparedValues: preparedValues,
                    context: modelContext
                )
                didToggle = true
            } catch {
            }
        }
        if isTimeEditing { onEditTime(set, .close) }
        clearFocusedFieldForThisSet()
        if didToggle {
            onExerciseInteraction()
        }
    }

    private func prepareValuesForSetAction(
        completesSet: Bool
    ) -> ActiveWorkoutSetInput.Values {
        defer { onPreviewChange(nil) }
        return input.preparedValuesForSetAction(
            current: inputValues,
            weightUnit: weightUnit,
            completesSet: completesSet,
            isCompleted: set.isCompleted,
            suggestions: suggestions
        )
    }

    private func publishPreview() {
        onPreviewChange(input.previewValues(current: inputValues, weightUnit: weightUnit))
    }

    private var inputValues: ActiveWorkoutSetInput.Values {
        ActiveWorkoutSetInput.Values(set)
    }

    private var ownFields: [WorkoutField] {
        [.setWeight(set.id), .setReps(set.id)]
    }

    private func refreshSetInputRegistration() {
        guard let commitRegistrationID else { return }
        setInputRegistry.updateRegistration(
            commitRegistrationID,
            commit: { commitDraftsIfNeeded() },
            prepareForRPESelection: prepareValuesForSetAction
        )
    }

    private func clearFocusedFieldForThisSet() {
        if isWeightFocused || isRepsFocused {
            withAnimation(.workoutFocusDismissal) { focusedField.wrappedValue = nil }
        }
    }
}
