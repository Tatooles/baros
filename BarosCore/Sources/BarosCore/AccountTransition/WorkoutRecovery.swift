import Foundation
import SwiftData

@MainActor
public enum WorkoutRecovery {
    public static func activeSessions(in sessions: [WorkoutSession]) -> [WorkoutSession] {
        sessions.filter { $0.status == .active && !$0.isDeleted }.sorted {
            if $0.startedAt == $1.startedAt { return $0.id.uuidString < $1.id.uuidString }
            return $0.startedAt < $1.startedAt
        }
    }

    /// Whether any account on this device has an unfinished workout. True if the
    /// store can't say, so that signing out still warns about one.
    public static func hasActiveSession(context: ModelContext) -> Bool {
        let active = WorkoutSessionStatus.active.rawValue
        let count = try? context.fetchCount(FetchDescriptor<WorkoutSession>(
            predicate: #Predicate { $0.statusRaw == active && $0.deletedAt == nil }
        ))
        return count != 0
    }

    public static func hiddenSessions(in sessions: [WorkoutSession], owner: String?) -> [WorkoutSession] {
        activeSessions(in: sessions).filter { !$0.allowsHistoryMutation(ownerTokenIdentifier: owner) }
    }

    public static func discard(id: UUID?, expectedOwner: String?, currentOwner: String?,
                        engine: ActiveWorkoutEngine, context: ModelContext,
                        save: (ModelContext) throws -> Void = { try $0.save() }) throws {
        guard expectedOwner == currentOwner,
              let session = activeSessions(in: try context.fetch(FetchDescriptor<WorkoutSession>()))
                .first(where: { $0.id == id }) else {
            throw RecoveryError.changed
        }
        try engine.discardWorkout(session, context: context, save: save)
    }

    private enum RecoveryError: LocalizedError {
        case changed
        var errorDescription: String? { "The account or workout changed. Review the current state and try again." }
    }
}
