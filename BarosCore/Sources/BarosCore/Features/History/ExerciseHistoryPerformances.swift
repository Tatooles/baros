import Foundation
import SwiftData

/// One exercise's completed workouts and records, read from only that exercise's rows.
///
/// `ExerciseHistorySessionGroup.makeGroups` and `ExerciseHistorySummary.makeResolvedHistory`
/// give the same answers by walking every workout, which costs a query per relationship.
public struct ExerciseHistoryPerformances {
    public let groups: [ExerciseHistorySessionGroup]
    public let records: ExerciseHistoryRecords?

    public init(groups: [ExerciseHistorySessionGroup], equipmentRaw: String?) {
        self.groups = groups
        records = ExerciseHistoryRecords.make(from: groups, equipmentRaw: equipmentRaw)
    }

    public static func fetch(
        matching summary: ExerciseHistorySummary,
        ownerTokenIdentifier: String?,
        in context: ModelContext
    ) throws -> ExerciseHistoryPerformances {
        var candidates: [LoggedExercise] = []
        if let exerciseID = summary.exerciseID {
            candidates += try linkedLoggedExercises(to: exerciseID, in: context)
        }
        if !summary.snapshotFallbackIdentities.isEmpty {
            candidates += try unlinkedLoggedExercises(in: context)
        }
        return ExerciseHistoryPerformances(
            groups: ExerciseHistorySessionGroup.makeGroups(
                from: candidates,
                matching: summary,
                ownerTokenIdentifier: ownerTokenIdentifier
            ),
            equipmentRaw: summary.equipmentRaw
        )
    }

    /// The history `route` opens, or nil when it has no completed sets.
    public static func fetch(
        for route: ExerciseHistoryRoute,
        ownerTokenIdentifier: String?,
        in context: ModelContext
    ) throws -> (summary: ExerciseHistorySummary, performances: ExerciseHistoryPerformances)? {
        if let exerciseID = route.exerciseID {
            let linked = try linkedLoggedExercises(to: exerciseID, in: context)
            if try !hasUnlinkedHistory(resemblingExercise: exerciseID, linked: linked, in: context) {
                return linkedHistory(
                    of: exerciseID,
                    from: linked,
                    ownerTokenIdentifier: ownerTokenIdentifier
                )
            }
        }

        // Which exercise owns an unlinked row depends on every workout, so ask the full index.
        let summary = ExerciseHistorySummary.makeResolvedHistory(
            from: try context.fetch(FetchDescriptor<WorkoutSession>(
                sortBy: [SortDescriptor(\.startedAt, order: .reverse)]
            )),
            exercises: try context.fetch(FetchDescriptor<Exercise>(sortBy: [SortDescriptor(\.name)])),
            ownerTokenIdentifier: ownerTokenIdentifier
        ).summary(for: route)
        return try summary.map { summary in
            (summary, try fetch(matching: summary, ownerTokenIdentifier: ownerTokenIdentifier, in: context))
        }
    }

    /// The index gives an unlinked row to an exercise only when its snapshot matches one of the
    /// exercise's linked rows or the exercise's current library entry.
    private static func hasUnlinkedHistory(
        resemblingExercise exerciseID: UUID,
        linked: [LoggedExercise],
        in context: ModelContext
    ) throws -> Bool {
        let unlinked = try unlinkedLoggedExercises(in: context)
        guard !unlinked.isEmpty else { return false }
        let exercises = try context.fetch(FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.id == exerciseID }
        ))
        let identities = Set(linked.map(ExerciseHistorySnapshotIdentity.init(loggedExercise:)))
            .union(exercises.map(ExerciseHistorySnapshotIdentity.init(exercise:)))
        return unlinked.contains {
            identities.contains(ExerciseHistorySnapshotIdentity(loggedExercise: $0))
        }
    }

    private static func linkedHistory(
        of exerciseID: UUID,
        from linked: [LoggedExercise],
        ownerTokenIdentifier: String?
    ) -> (summary: ExerciseHistorySummary, performances: ExerciseHistoryPerformances)? {
        var summary = ExerciseHistorySummary(
            id: ExerciseHistoryRoute(exerciseID: exerciseID, name: "").id,
            exerciseID: exerciseID,
            name: "",
            lastPerformedAt: .distantPast,
            completedSetCount: 0,
            performanceSessionIDs: [],
            snapshotFallbackIdentities: []
        )
        let groups = ExerciseHistorySessionGroup.makeGroups(
            from: linked,
            matching: summary,
            ownerTokenIdentifier: ownerTokenIdentifier
        )
        guard let latest = groups.first, let loggedExercise = latest.setEntries.first?.loggedExercise else {
            return nil
        }
        summary.name = loggedExercise.exerciseSnapshotName
        summary.equipmentRaw = loggedExercise.resolvedSnapshotEquipmentRaw
        summary.primaryMuscleGroupRaw = loggedExercise.resolvedSnapshotPrimaryMuscleGroupRaw
        summary.lastPerformedAt = latest.startedAt
        summary.completedSetCount = groups.reduce(0) { $0 + $1.completedSetCount }
        summary.performanceSessionIDs = Set(groups.map(\.id))
        return (summary, ExerciseHistoryPerformances(groups: groups, equipmentRaw: summary.equipmentRaw))
    }

    private static func linkedLoggedExercises(
        to exerciseID: UUID,
        in context: ModelContext
    ) throws -> [LoggedExercise] {
        var descriptor = FetchDescriptor<LoggedExercise>(predicate: #Predicate { loggedExercise in
            loggedExercise.deletedAt == nil && loggedExercise.exercise?.id == exerciseID
        })
        descriptor.relationshipKeyPathsForPrefetching = [\.session, \.sets]
        return try context.fetch(descriptor)
    }

    /// Snapshot names compare with Swift's `lowercased()`, which a predicate can't reproduce, so
    /// callers match these in memory.
    private static func unlinkedLoggedExercises(in context: ModelContext) throws -> [LoggedExercise] {
        try context.fetch(FetchDescriptor<LoggedExercise>(predicate: #Predicate { loggedExercise in
            loggedExercise.deletedAt == nil && loggedExercise.exercise == nil
        }))
    }
}
