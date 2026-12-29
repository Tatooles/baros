import BarosCore
import SwiftUI

extension View {
    func workoutInputTapTarget<Focus: Hashable>(
        _ focusedField: FocusState<Focus?>.Binding,
        equals focusTarget: Focus
    ) -> some View {
        contentShape(
            RoundedRectangle(cornerRadius: AppTheme.fieldCornerRadius, style: .continuous)
        )
        .onTapGesture {
            guard focusedField.wrappedValue != focusTarget else { return }
            focusedField.wrappedValue = focusTarget
        }
    }
}

/// The row above the keyboard. A solid row stops taps from reaching the set
/// scrolled behind it. Without the background, sets that show beside the
/// buttons stay visible and tappable.
struct KeyboardBar<Content: View>: View {
    var isSolid = false
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 10) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .frame(height: 50)
        .padding(.horizontal, AppTheme.shellPadding)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background {
            if isSolid {
                AppTheme.canvasBackground
                    .ignoresSafeArea(edges: .bottom)
                    .onTapGesture {}
                    .accessibilityHidden(true)
            }
        }
        // The keyboard reveal clears the text field, not the taller highlight
        // around its set. This room keeps the whole set above the row.
        .padding(.top, 14)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

extension View {
    func keyboardBarCapsule() -> some View {
        font(.headline)
            .foregroundStyle(AppTheme.brandAccentForeground)
            .glassEffect(.regular.interactive(), in: Capsule())
            .contentShape(Capsule())
    }

    /// Floating buttons sit over the sets, so a near miss counts as a tap on
    /// the button. Neighbors split the gap between them.
    func nearMissTarget(leading: CGFloat, trailing: CGFloat, action: @escaping () -> Void) -> some View {
        background {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: action)
                .accessibilityHidden(true)
                .padding(.top, -12)
                .padding(.bottom, -8)
                .padding(.leading, -leading)
                .padding(.trailing, -trailing)
        }
    }
}

struct RPEToolbarButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("RPE")
                .frame(width: 104, height: 50)
                .keyboardBarCapsule()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("RPEToolbarButton")
        .nearMissTarget(leading: 10, trailing: 5, action: action)
    }
}

struct CloseKeyboardButton: View {
    let accessibilityIdentifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "keyboard.chevron.compact.down")
                .frame(width: 66, height: 50)
                .keyboardBarCapsule()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close Keyboard")
        .accessibilityIdentifier(accessibilityIdentifier)
        .nearMissTarget(leading: 5, trailing: AppTheme.shellPadding, action: action)
    }
}

struct WorkoutProgressiveNoteAddButton<Focus: Hashable>: View {
    let title: String
    let systemImage: String
    let accessibilityIdentifier: String
    let focusTarget: Focus
    @Binding var isRevealed: Bool
    var focusedField: FocusState<Focus?>.Binding

    var body: some View {
        Button {
            isRevealed = true
            Task { @MainActor in
                await Task.yield()
                focusedField.wrappedValue = focusTarget
            }
        } label: {
            Label {
                Text(title)
                    .foregroundStyle(AppTheme.textSecondary)
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(AppTheme.brandAccentForeground)
            }
            .font(.subheadline.weight(.medium))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

struct WorkoutProgressiveNoteControl<Focus: Hashable>: View {
    private let commitOnFocusLoss: ((String) -> Void)?
    let addTitle: String
    let addSystemImage: String
    let placeholder: String
    let accessibilityLabel: String
    let addAccessibilityIdentifier: String
    let fieldAccessibilityIdentifier: String
    let addAccessibilityHint: String?
    let addButtonHorizontalPadding: CGFloat
    let focusTarget: Focus
    @Binding private var notes: String
    @Binding var isRevealed: Bool
    var focusedField: FocusState<Focus?>.Binding
    @State private var draft: String?

    init(
        notes: Binding<String>,
        addTitle: String,
        addSystemImage: String,
        placeholder: String,
        accessibilityLabel: String,
        addAccessibilityIdentifier: String,
        fieldAccessibilityIdentifier: String,
        addAccessibilityHint: String?,
        addButtonHorizontalPadding: CGFloat,
        focusTarget: Focus,
        isRevealed: Binding<Bool>,
        focusedField: FocusState<Focus?>.Binding,
        commitOnFocusLoss: ((String) -> Void)? = nil
    ) {
        self.commitOnFocusLoss = commitOnFocusLoss
        self.addTitle = addTitle
        self.addSystemImage = addSystemImage
        self.placeholder = placeholder
        self.accessibilityLabel = accessibilityLabel
        self.addAccessibilityIdentifier = addAccessibilityIdentifier
        self.fieldAccessibilityIdentifier = fieldAccessibilityIdentifier
        self.addAccessibilityHint = addAccessibilityHint
        self.addButtonHorizontalPadding = addButtonHorizontalPadding
        self.focusTarget = focusTarget
        _notes = notes
        _isRevealed = isRevealed
        self.focusedField = focusedField
    }

    var body: some View {
        Group {
            if isNoteVisible {
                TextField(
                    placeholder,
                    text: editorBinding,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.body)
                .foregroundStyle(AppTheme.textPrimary)
                .lineLimit(1...6)
                .focused(focusedField, equals: focusTarget)
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
                .frame(minHeight: 44, alignment: .topLeading)
                .workoutInputTapTarget(focusedField, equals: focusTarget)
                .background(
                    isFocused ? AnyShapeStyle(AppTheme.brandAccentMuted) : AnyShapeStyle(Color.clear),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .animation(.easeOut(duration: 0.15), value: isFocused)
                .accessibilityLabel(Text(verbatim: accessibilityLabel))
                .accessibilityIdentifier(fieldAccessibilityIdentifier)
                .onChange(of: focusedField.wrappedValue) { previousField, newField in
                    if newField == focusTarget {
                        isRevealed = true
                    } else if previousField == focusTarget {
                        commitAndUpdateDisclosure()
                    }
                }
                .onDisappear {
                    commitAndUpdateDisclosure()
                }
            } else {
                addButton
                    .padding(.horizontal, addButtonHorizontalPadding)
            }
        }
        .animation(.easeOut(duration: 0.15), value: isNoteVisible)
    }

    @ViewBuilder
    private var addButton: some View {
        let button = WorkoutProgressiveNoteAddButton(
            title: addTitle,
            systemImage: addSystemImage,
            accessibilityIdentifier: addAccessibilityIdentifier,
            focusTarget: focusTarget,
            isRevealed: $isRevealed,
            focusedField: focusedField
        )

        if let addAccessibilityHint {
            button.accessibilityHint(Text(verbatim: addAccessibilityHint))
        } else {
            button
        }
    }

    private var isNoteVisible: Bool {
        isRevealed || !currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var editorBinding: Binding<String> {
        Binding(
            get: { currentText },
            set: { newValue in
                // Focus changes can write the current value back into the binding.
                // Do not create a draft (and a later model save) for that no-op.
                guard newValue != currentText else { return }
                if commitOnFocusLoss == nil {
                    notes = newValue
                } else {
                    draft = newValue
                }
            }
        )
    }

    private var currentText: String {
        draft ?? notes
    }

    private var isFocused: Bool {
        focusedField.wrappedValue == focusTarget
    }

    private func commitAndUpdateDisclosure() {
        let shouldHide = currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        commitIfNeeded()
        if shouldHide {
            isRevealed = false
        }
    }

    private func commitIfNeeded() {
        guard let commitOnFocusLoss, let draft else { return }
        commitOnFocusLoss(draft)
        self.draft = nil
    }
}

struct WorkoutExerciseProgress {
    var completed: Int
    var total: Int

    var isComplete: Bool {
        completed == total && total > 0
    }
}

struct WorkoutExerciseHeaderContent: View {
    let title: String
    let metadata: String?
    let progress: WorkoutExerciseProgress
    var isCollapsed: Bool?
    var titleTrailingInset: CGFloat = 0
    static let progressPillContentMinWidth: CGFloat = 28
    static let progressPillHorizontalPadding: CGFloat = 12
    @ScaledMetric(relativeTo: .footnote) private var progressPillContentMinWidth = Self.progressPillContentMinWidth

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if let isCollapsed {
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(AppTheme.textSecondary)
                    .rotationEffect(.degrees(isCollapsed ? -90 : 0))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(WorkoutFormatters.exerciseHeaderTitle(title))
                    .font(.title3.weight(.bold))
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(isCollapsed == true ? 1 : nil)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, titleTrailingInset)

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let metadata {
                        Text(metadata)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(AppTheme.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    Text("\(progress.completed)/\(progress.total)")
                        .font(.footnote.weight(.bold).monospacedDigit())
                        .foregroundStyle(progress.isComplete ? AppTheme.brandAccentForeground : AppTheme.textSecondary)
                        .frame(minWidth: progressPillContentMinWidth)
                        .padding(.horizontal, Self.progressPillHorizontalPadding)
                        .padding(.vertical, 6)
                        .background(
                            progress.isComplete ? AnyShapeStyle(AppTheme.brandAccentMuted) : AnyShapeStyle(AppTheme.recessedSurface),
                            in: Capsule()
                        )
                }
            }
        }
    }
}

struct WorkoutSetColumnHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .tracking(0.6)
            .foregroundStyle(AppTheme.textSecondary)
            .frame(maxWidth: .infinity)
    }
}

struct WorkoutTitleField<Focus: Hashable>: View {
    let placeholder: String
    @Binding var text: String
    let focusTarget: Focus
    var focusedField: FocusState<Focus?>.Binding
    let accessibilityIdentifier: String

    var body: some View {
        TextField(placeholder, text: $text)
            .font(.title.weight(.bold))
            .foregroundStyle(AppTheme.textPrimary)
            .lineLimit(1)
            .focused(focusedField, equals: focusTarget)
            .submitLabel(.done)
            .accessibilityHint("Double-tap to edit the workout name")
            .accessibilityIdentifier(accessibilityIdentifier)
            .padding(.leading, 12)
            .padding(.trailing, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .workoutInputTapTarget(focusedField, equals: focusTarget)
            .background(
                isFocused ? AnyShapeStyle(AppTheme.fieldSurface) : AnyShapeStyle(Color.clear),
                in: RoundedRectangle(cornerRadius: AppTheme.fieldCornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.fieldCornerRadius, style: .continuous)
                    .strokeBorder(isFocused ? AppTheme.brandFocus : .clear, lineWidth: 1.5)
            )
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }

    private var isFocused: Bool {
        focusedField.wrappedValue == focusTarget
    }
}

struct LabeledWorkoutTitleField<Focus: Hashable>: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    let focusTarget: Focus
    var focusedField: FocusState<Focus?>.Binding
    let accessibilityIdentifier: String
    let labelIdentifier: String
    let editAffordanceIdentifier: String
    var titleFont: Font = .title.weight(.bold)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(.caption.weight(.semibold))
                .tracking(0.6)
                .foregroundStyle(AppTheme.textSecondary)
                .padding(.horizontal, 12)
                .accessibilityIdentifier(labelIdentifier)

            HStack(spacing: 6) {
                TextField(placeholder, text: $text)
                    .font(titleFont)
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)
                    .focused(focusedField, equals: focusTarget)
                    .submitLabel(.done)
                    .accessibilityHint("Double-tap to edit the workout name")
                    .accessibilityIdentifier(accessibilityIdentifier)

                Button {
                    focusedField.wrappedValue = focusTarget
                } label: {
                    Image(systemName: "pencil")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isFocused ? AppTheme.brandAccentForeground : AppTheme.textSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .accessibilityIdentifier(editAffordanceIdentifier)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Edit workout name")
                .accessibilityIdentifier(editAffordanceIdentifier)
            }
            .padding(.leading, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .workoutInputTapTarget(focusedField, equals: focusTarget)
            .background(
                AppTheme.fieldSurface,
                in: RoundedRectangle(cornerRadius: AppTheme.fieldCornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.fieldCornerRadius, style: .continuous)
                    .strokeBorder(isFocused ? AppTheme.brandFocus : .clear, lineWidth: 1.5)
            )
            .animation(.easeOut(duration: 0.15), value: isFocused)
        }
    }

    private var isFocused: Bool {
        focusedField.wrappedValue == focusTarget
    }
}

private struct WorkoutNumericFocusChrome<Focus: Hashable>: View {
    let focusTarget: Focus
    var focusedField: FocusState<Focus?>.Binding

    var body: some View {
        let isFocused = focusedField.wrappedValue == focusTarget

        RoundedRectangle(cornerRadius: AppTheme.fieldCornerRadius, style: .continuous)
            .fill(AppTheme.fieldSurface)
            .overlay {
                RoundedRectangle(cornerRadius: AppTheme.fieldCornerRadius, style: .continuous)
                    .strokeBorder(isFocused ? AppTheme.brandFocus : .clear, lineWidth: 1.5)
            }
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

struct WorkoutNumericTextField<Focus: Hashable>: View {
    let placeholder: String
    @Binding var text: String
    let keyboard: UIKeyboardType
    let focusTarget: Focus
    var focusedField: FocusState<Focus?>.Binding
    let accessibilityIdentifier: String

    var body: some View {
        TextField(placeholder, text: $text)
            .keyboardType(keyboard)
            .multilineTextAlignment(.center)
            .font(.body.weight(.semibold))
            .fontDesign(.rounded)
            .foregroundStyle(AppTheme.textPrimary)
            .focused(focusedField, equals: focusTarget)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .workoutInputTapTarget(focusedField, equals: focusTarget)
            .background {
                WorkoutNumericFocusChrome(
                    focusTarget: focusTarget,
                    focusedField: focusedField
                )
            }
            .reportsEditedSetCell(focusedField.wrappedValue == focusTarget)
            .accessibilityIdentifier(accessibilityIdentifier)
    }
}

struct WorkoutNotesField<Focus: Hashable>: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    let focusTarget: Focus
    var focusedField: FocusState<Focus?>.Binding
    let accessibilityIdentifier: String

    var body: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.caption2.weight(.bold))
                    .tracking(1.8)
                    .foregroundStyle(AppTheme.textSecondary)
                TextField(placeholder, text: $text, axis: .vertical)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(4...6)
                    .focused(focusedField, equals: focusTarget)
                    .padding(12)
                    .workoutInputTapTarget(focusedField, equals: focusTarget)
                    .background(
                        AppTheme.fieldSurface,
                        in: RoundedRectangle(cornerRadius: AppTheme.fieldCornerRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.fieldCornerRadius, style: .continuous)
                            .strokeBorder(
                                focusedField.wrappedValue == focusTarget ? AppTheme.brandFocus : .clear,
                                lineWidth: 1.5
                            )
                    )
                    .animation(.easeOut(duration: 0.15), value: focusedField.wrappedValue == focusTarget)
                    .accessibilityIdentifier(accessibilityIdentifier)
            }
        }
    }
}

struct WorkoutAddRowButton: View {
    let title: String
    let accessibilityIdentifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "plus")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.brandAccentForeground)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}
