import BarosCore
import SwiftUI
import UIKit

/// A line that stays above the bar, such as what Save will delete.
struct ExerciseListWarning: Equatable {
    let text: String
    /// Whether it names one exercise, which a removal notice would only repeat.
    let namesOneExercise: Bool
}

/// The sheet's confirm button, such as Save or Done.
struct ExerciseListConfirmAction<Draft> {
    enum Result {
        /// Closes the sheet.
        case saved
        /// Keeps the sheet open with the draft as it is, as after a failed save.
        case kept
        /// Starts over from this draft, whose undo history is empty, as after the
        /// workout changed underneath the sheet.
        case startOver(Draft)
    }

    let title: String
    let accessibilityIdentifier: String
    var isEnabled: (Draft) -> Bool = { _ in true }
    let perform: (Draft) -> Result
}

/// Edits a workout's or a template's exercises as a draft: reorder, remove, add,
/// and link. Every edit can be undone until the confirm button, and Cancel or a
/// swipe down asks before it discards any.
struct ExerciseListSheet<Draft: ExerciseListDraft, Item: ReorderListExercise, Header: View>: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Draft
    /// The draft the sheet opened with, or last started over from.
    @State private var opened: Draft
    /// The list before each edit, latest last. Undo restores only the list, so a
    /// template's name stays as typed.
    @State private var history: [WorkoutExerciseList<Draft.Member>] = []
    @State private var notice: ReorderNotice?
    @State private var showsPicker = false
    @State private var confirmsDiscard = false

    private let title: String
    private let items: (Draft) -> [Item]
    private let append: (inout Draft, [Exercise], _ asSuperset: Bool) -> Void
    private let warning: (Draft) -> ExerciseListWarning?
    private let confirm: ExerciseListConfirmAction<Draft>
    private let header: (Binding<Draft>) -> Header

    init(
        title: String,
        draft: Draft,
        items: @escaping (Draft) -> [Item],
        append: @escaping (inout Draft, [Exercise], _ asSuperset: Bool) -> Void,
        warning: @escaping (Draft) -> ExerciseListWarning? = { _ in nil },
        confirm: ExerciseListConfirmAction<Draft>,
        @ViewBuilder header: @escaping (Binding<Draft>) -> Header
    ) {
        self.title = title
        _draft = State(initialValue: draft)
        _opened = State(initialValue: draft)
        self.items = items
        self.append = append
        self.warning = warning
        self.confirm = confirm
        self.header = header
    }

    var body: some View {
        let currentWarning = warning(draft)
        let canConfirm = confirm.isEnabled(draft)
        NavigationStack {
            ReorderExercisesList(
                exercises: items(draft),
                rearrange: { order, groups in
                    edit {
                        draft.list.reorder(order)
                        draft.list.regroup(groups)
                    }
                },
                remove: remove,
                add: showPicker,
                undo: history.isEmpty ? nil : { undo() },
                notice: $notice,
                warning: currentWarning?.text
            ) {
                header($draft)
            }
            .background(AppTheme.canvasBackground.ignoresSafeArea())
            .overlay {
                if draft.list.members.isEmpty {
                    Text("No exercises")
                        .font(.body)
                        .foregroundStyle(AppTheme.textSecondary)
                        .accessibilityIdentifier("ReorderExercisesEmptyState")
                }
            }
            .navigationDestination(isPresented: $showsPicker) {
                ExercisePickerView(
                    mode: .add(existingExerciseIDs: draft.list.exerciseIDs),
                    showsCancel: false
                ) { exercises, asSuperset in
                    edit { append(&draft, exercises, asSuperset) }
                    showsPicker = false
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                        .accessibilityIdentifier("CancelReorderExercisesButton")
                        .confirmationDialog("Discard your changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                            Button("Discard Changes", role: .destructive) { dismiss() }
                            Button("Keep Editing", role: .cancel) {}
                        }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: save) {
                        Text(confirm.title).foregroundStyle(canConfirm ? AppTheme.onBrandAccent : AppTheme.textTertiary)
                    }
                    .accessibilityHint(currentWarning?.text ?? "")
                    .buttonStyle(.glassProminent)
                    .tint(AppTheme.brandAccentFill)
                    .disabled(!canConfirm)
                    .accessibilityIdentifier(confirm.accessibilityIdentifier)
                }
            }
        }
        // A swipe down would discard edits without asking; Cancel asks instead.
        .interactiveDismissDisabled(draft.differs(from: opened))
        .presentationDragIndicator(.visible)
    }

    /// Keeps the list from before an edit, for Undo.
    private func edit(_ change: () -> Void) {
        history.append(draft.list)
        change()
    }

    private func undo() {
        guard let previous = history.popLast() else { return }
        notice = nil
        // Instant when only the grouping changed, as linking is.
        if previous.members.map(\.id) == draft.list.members.map(\.id) {
            withoutAnimation { draft.list = previous }
        } else {
            withAnimation(.snappy(duration: 0.3)) { draft.list = previous }
        }
    }

    /// Removes at once. The notice names it, any warning it changes stays in view,
    /// and Undo lasts until the sheet closes.
    private func remove(_ id: UUID) {
        guard let removed = items(draft).first(where: { $0.id == id }) else { return }
        let warningBefore = warning(draft)
        edit { draft.list.remove([id]) }
        let title = "Removed \(removed.name)"
        // What the removal costs shows in the lasting warning above the bar. When that
        // warning names this exercise, a notice would only repeat it, so VoiceOver hears
        // the removal and the warning together instead.
        if let warning = warning(draft), warning != warningBefore {
            if warning.namesOneExercise {
                notice = nil
                AccessibilityNotification.Announcement("\(title). \(warning.text)").post()
            } else {
                notice = ReorderNotice(title: title, spoken: warning.text)
            }
        } else {
            notice = ReorderNotice(title: title)
        }
    }

    private func showPicker() {
        // The picker covers the sheet, so typing above the list, such as a template's
        // name, ends first.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        showsPicker = true
    }

    private func cancel() {
        if draft.differs(from: opened) { confirmsDiscard = true } else { dismiss() }
    }

    private func save() {
        switch confirm.perform(draft) {
        case .saved:
            dismiss()
        case .kept:
            break
        case let .startOver(fresh):
            draft = fresh
            opened = fresh
            history = []
            notice = nil
        }
    }
}

extension ExerciseListSheet where Header == EmptyView {
    init(
        title: String,
        draft: Draft,
        items: @escaping (Draft) -> [Item],
        append: @escaping (inout Draft, [Exercise], _ asSuperset: Bool) -> Void,
        warning: @escaping (Draft) -> ExerciseListWarning? = { _ in nil },
        confirm: ExerciseListConfirmAction<Draft>
    ) {
        self.init(
            title: title, draft: draft, items: items, append: append, warning: warning, confirm: confirm
        ) { _ in EmptyView() }
    }
}
