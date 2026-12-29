import Foundation
import SwiftData

public struct ExerciseHistorySaveChanges {
    private let changes: PreviousSetsCacheSaveChanges

    public init(_ changes: PreviousSetsCacheSaveChanges) {
        self.changes = changes
    }

    /// Pass `includingInserts` when no query on `WorkoutSession` or `Exercise` reports new rows.
    @MainActor
    public func affectsCompletedHistory(in context: ModelContext, includingInserts: Bool = false) -> Bool {
        if changes.invalidatedAllIdentifiers {
            return true
        }
        if changes.deletedIDs.contains(where: Self.isHistoryInput) {
            return true
        }
        let changedIDs = includingInserts ? changes.updatedIDs.union(changes.insertedIDs) : changes.updatedIDs
        return changedIDs.contains { identifier in
            Self.isHistoryInput(identifier)
                && !Self.belongsToNonCompletedWorkout(identifier, in: context)
        }
    }

    private static func isHistoryInput(_ identifier: PersistentIdentifier) -> Bool {
        switch identifier.entityName {
        case String(describing: WorkoutSession.self),
             String(describing: LoggedExercise.self),
             String(describing: LoggedSet.self),
             String(describing: Exercise.self):
            true
        default:
            false
        }
    }

    @MainActor
    private static func belongsToNonCompletedWorkout(
        _ identifier: PersistentIdentifier,
        in context: ModelContext
    ) -> Bool {
        let session: WorkoutSession?
        switch identifier.entityName {
        case String(describing: WorkoutSession.self):
            session = context.registeredModel(for: identifier)
        case String(describing: LoggedExercise.self):
            let loggedExercise: LoggedExercise? = context.registeredModel(for: identifier)
            session = loggedExercise?.session
        case String(describing: LoggedSet.self):
            let set: LoggedSet? = context.registeredModel(for: identifier)
            session = set?.loggedExercise?.session
        default:
            session = nil
        }
        guard let session else { return false }
        return session.status != .completed
    }
}
