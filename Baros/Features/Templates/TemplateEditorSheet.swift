import BarosCore
import SwiftData
import SwiftUI

struct TemplateEditorSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(CurrentOwnerCoordinator.self) private var currentOwnerCoordinator
    @Environment(SyncScheduler.self) private var syncScheduler
    @Query private var exercises: [Exercise]
    let template: WorkoutTemplate?
    private let original: WorkoutTemplateDraft
    @State private var showsSaveError = false
    @FocusState private var isNameFocused: Bool

    init(template: WorkoutTemplate?) {
        self.init(template: template, draft: WorkoutTemplateDraft(template: template))
    }

    init(newDraft: WorkoutTemplateDraft) {
        self.init(template: nil, draft: newDraft)
    }

    private init(template: WorkoutTemplate?, draft: WorkoutTemplateDraft) {
        self.template = template
        original = draft
    }

    private var exercisesByID: [UUID: Exercise] {
        exercises.visibleByID(to: currentOwnerCoordinator.localDataOwnerTokenIdentifier)
    }

    var body: some View {
        let exercisesByID = exercisesByID
        ExerciseListSheet(
            title: template == nil ? "New Template" : "Edit Template",
            draft: original,
            items: { TemplateExerciseItem.items(for: $0.entries, exercisesByID: exercisesByID) },
            append: { draft, exercises, asSuperset in draft.append(exercises, asSuperset: asSuperset) },
            confirm: ExerciseListConfirmAction(
                title: "Save",
                accessibilityIdentifier: "SaveTemplateButton",
                isEnabled: \.canSave,
                perform: save
            )
        ) { draft in
            nameField(draft.name)
        }
        .onAppear {
            if original.name.isEmpty { isNameFocused = true }
        }
        .alert("Couldn't Save Template", isPresented: $showsSaveError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your changes are still here. Tap Save to try again.")
        }
    }

    private func nameField(_ name: Binding<String>) -> some View {
        TextField("Template Name", text: name)
            .font(.title3.weight(.semibold))
            .foregroundStyle(AppTheme.textPrimary)
            .textInputAutocapitalization(.words)
            .submitLabel(.done)
            .focused($isNameFocused)
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .background(
                RoundedRectangle(cornerRadius: ReorderExerciseRow.cornerRadius, style: .continuous)
                    .fill(AppTheme.groupedSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ReorderExerciseRow.cornerRadius, style: .continuous)
                    .stroke(AppTheme.subtleBorder)
            )
            .accessibilityIdentifier("TemplateNameField")
    }

    private func save(_ draft: WorkoutTemplateDraft) -> ExerciseListConfirmAction<WorkoutTemplateDraft>.Result {
        let service = WorkoutTemplateMutationService(syncScheduler: syncScheduler)
        let owner = currentOwnerCoordinator.localDataOwnerTokenIdentifier
        let entries = draft.refreshedEntries(exercisesByID: exercisesByID)
        do {
            if let template {
                try service.updateTemplate(
                    template, name: draft.trimmedName, entries: entries,
                    ownerTokenIdentifier: owner, context: modelContext
                )
            } else {
                try service.createTemplate(
                    name: draft.trimmedName, entries: entries,
                    ownerTokenIdentifier: owner, context: modelContext
                )
            }
            return .saved
        } catch {
            modelContext.rollback()
            showsSaveError = true
            return .kept
        }
    }
}
