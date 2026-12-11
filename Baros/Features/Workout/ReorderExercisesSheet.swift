import BarosCore
import SwiftData
import SwiftUI

/// The Active Workout's exercise list sheet. Save writes the draft through the
/// engine in one change, and a workout changed underneath starts the sheet over.
struct ReorderExercisesSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(CurrentOwnerCoordinator.self) private var currentOwnerCoordinator
    let session: WorkoutSession
    @Bindable var engine: ActiveWorkoutEngine
    @Query private var sessions: [WorkoutSession]
    @State private var alert: SaveAlert?
    private let draft: WorkoutExerciseListDraft

    private enum SaveAlert: String, Identifiable {
        case failure, conflict
        var id: Self { self }
    }

    init(session: WorkoutSession, engine: ActiveWorkoutEngine) {
        self.session = session
        self.engine = engine
        draft = WorkoutExerciseListDraft(session: session)
    }

    var body: some View {
        ExerciseListSheet(
            title: "Edit Workout",
            draft: draft,
            items: \.exercises,
            append: { draft, exercises, asSuperset in
                draft.append(exercises, asSuperset: asSuperset, history: WorkoutExerciseListHistory(
                    sessions, ownerTokenIdentifier: currentOwnerCoordinator.localDataOwnerTokenIdentifier
                ))
            },
            warning: Self.pendingLossWarning,
            confirm: ExerciseListConfirmAction(
                title: "Save",
                accessibilityIdentifier: "SaveReorderExercisesButton",
                // Nothing to save until something changes.
                isEnabled: \.hasChanges,
                perform: save
            )
        )
        .alert(item: $alert) { alert in
            switch alert {
            case .failure:
                Alert(
                    title: Text("Couldn't Save Changes"),
                    message: Text("Your workout wasn't changed. Tap Save to retry, or Cancel to discard your edits."),
                    dismissButton: .cancel(Text("OK"))
                )
            case .conflict:
                Alert(
                    title: Text("Workout Changed"),
                    message: Text("The current exercises have been reloaded. Review them before making your changes again."),
                    dismissButton: .cancel(Text("OK"))
                )
            }
        }
    }

    /// Stays above the bar while saving would delete entered sets, from every removal
    /// still in the draft, so the loss is in view right up to Save.
    private static func pendingLossWarning(_ draft: WorkoutExerciseListDraft) -> ExerciseListWarning? {
        let loss = draft.pendingSetLoss
        guard loss.sets > 0 else { return nil }
        let sets = loss.sets == 1 ? "1 set" : "\(loss.sets) sets"
        // One source is named, so the warning still says what it means once the notice goes.
        let source = loss.exercises == 1
            ? draft.lossyRemovedExerciseNames.first.map { " from \($0)" } ?? ""
            : " from \(loss.exercises) exercises"
        return ExerciseListWarning(
            text: "Save deletes \(sets) with entered values\(source)",
            namesOneExercise: loss.exercises == 1
        )
    }

    private func save(_ draft: WorkoutExerciseListDraft) -> ExerciseListConfirmAction<WorkoutExerciseListDraft>.Result {
        guard draft.baseline == WorkoutExerciseListSnapshot(session: session) else { return reload() }
        do {
            try engine.applyExerciseListChanges(
                in: session, orderedIDs: draft.orderedIDs, baseline: draft.baseline,
                additions: draft.additions, supersetGroupIDs: draft.supersetGroupIDs,
                ownerTokenIdentifier: currentOwnerCoordinator.localDataOwnerTokenIdentifier,
                context: modelContext
            )
            return .saved
        } catch ActiveWorkoutEngineError.invalidExerciseReorder {
            return reload()
        } catch {
            alert = .failure
            return .kept
        }
    }

    /// Starts over from the saved workout, whose history no longer applies.
    private func reload() -> ExerciseListConfirmAction<WorkoutExerciseListDraft>.Result {
        alert = .conflict
        return .startOver(WorkoutExerciseListDraft(session: session))
    }
}
