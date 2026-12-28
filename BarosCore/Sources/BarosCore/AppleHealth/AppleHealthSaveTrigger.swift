import SwiftData

extension PreviousSetsCacheSaveChanges {
    /// Whether Apple Health needs a pass after this save. Includes a synced edit or tombstone for an old workout.
    public var touchesWorkouts: Bool {
        invalidatedAllIdentifiers || insertedIDs.union(updatedIDs).union(deletedIDs).contains {
            $0.entityName == String(describing: WorkoutSession.self)
        }
    }
}
