import Foundation
import SwiftData

/// Holds the last answer for the workout on screen and decides which saves need a new lookup.
@MainActor
public final class PreviousSetsCacheLoaderCache {
    private struct ActiveStructureKey: Equatable {
        private struct ExerciseEntry: Equatable {
            let id: UUID
            let routeID: String
            let sourceLoggedExerciseID: UUID?
            let setIDs: [UUID]
        }

        let sessionID: UUID
        let sourceSessionID: UUID?
        private let exerciseEntries: [ExerciseEntry]

        init(session: WorkoutSession) {
            sessionID = session.id
            sourceSessionID = session.source == .pastWorkout ? session.sourceSessionID : nil
            exerciseEntries = session.sortedLoggedExercises.map { loggedExercise in
                ExerciseEntry(
                    id: loggedExercise.id,
                    routeID: ExerciseHistoryRoute(loggedExercise: loggedExercise).id,
                    sourceLoggedExerciseID: loggedExercise.sourceLoggedExerciseID,
                    setIDs: loggedExercise.sortedSets.map(\.id)
                )
            }
        }
    }

    private var activeStructureKey: ActiveStructureKey?
    private var lastResult: [UUID: [PreviousSetPerformance]]?
    private let lookup: @MainActor (WorkoutSession, String?, ModelContext) throws -> [UUID: [PreviousSetPerformance]]

    public init(
        lookup: @escaping @MainActor (WorkoutSession, String?, ModelContext) throws -> [UUID: [PreviousSetPerformance]]
            = PreviousSetPerformance.lastCompletedSetsByExerciseID(in:ownerTokenIdentifier:context:)
    ) {
        self.lookup = lookup
    }

    public func reloadIfNeeded(
        after notification: Notification,
        session: WorkoutSession,
        context: ModelContext,
        ownerTokenIdentifier: String?,
        onUpdate: ([UUID: [PreviousSetPerformance]]) -> Void
    ) {
        if let savedContext = notification.object as? ModelContext,
           savedContext.container !== context.container {
            return
        }
        let changes = PreviousSetsCacheSaveChanges(notification: notification)
        guard !changes.containsOnlySyncBookkeeping else { return }
        guard PreviousSetsCacheReloadPolicy.shouldReload(
            insertedIDs: changes.insertedIDs,
            updatedIDs: changes.updatedIDs,
            deletedIDs: changes.deletedIDs,
            activeGraphIDs: activeGraphIDs(for: session),
            activeStructureChanged: activeStructureChanged(for: session),
            invalidatedAllIdentifiers: changes.invalidatedAllIdentifiers
        ) else { return }

        reload(
            session: session,
            context: context,
            ownerTokenIdentifier: ownerTokenIdentifier,
            onUpdate: onUpdate
        )
    }

    private func activeGraphIDs(for session: WorkoutSession) -> Set<PersistentIdentifier> {
        var identifiers: Set<PersistentIdentifier> = [session.persistentModelID]
        for loggedExercise in session.loggedExercises {
            identifiers.insert(loggedExercise.persistentModelID)
            identifiers.formUnion(loggedExercise.sets.map(\.persistentModelID))
        }
        return identifiers
    }

    private func activeStructureChanged(for session: WorkoutSession) -> Bool {
        ActiveStructureKey(session: session) != activeStructureKey
    }

    public func reload(
        session: WorkoutSession,
        context: ModelContext,
        ownerTokenIdentifier: String?,
        onUpdate: ([UUID: [PreviousSetPerformance]]) -> Void
    ) {
        // Finishing saves too, and the workout's screen is about to close.
        guard session.status == .active,
              let result = try? lookup(session, ownerTokenIdentifier, context) else { return }
        activeStructureKey = ActiveStructureKey(session: session)
        guard result != lastResult else { return }
        lastResult = result
        onUpdate(result)
    }
}
