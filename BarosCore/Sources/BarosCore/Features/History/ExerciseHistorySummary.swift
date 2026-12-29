import Foundation

public struct ExerciseHistorySummary: Identifiable, Hashable {
    public var id: String
    var exerciseID: UUID?
    public var name: String
    public var equipmentRaw: String?
    var primaryMuscleGroupRaw: String?
    var lastPerformedAt: Date
    var completedSetCount: Int
    var performanceSessionIDs: Set<UUID>
    var snapshotFallbackIdentities: Set<ExerciseHistorySnapshotIdentity>

    public var performanceCount: Int {
        performanceSessionIDs.count
    }

    var lastPerformedLabel: String {
        WorkoutFormatters.compactDate(lastPerformedAt)
    }

    var performanceSummaryLabel: String {
        let workoutLabel = performanceCount == 1 ? "workout" : "workouts"
        return "Last: \(lastPerformedLabel) · \(performanceCount) \(workoutLabel)"
    }

    var historyDetailSummaryLabel: String {
        let setLabel = completedSetCount == 1 ? "set" : "sets"
        return "\(performanceSummaryLabel) · \(completedSetCount) \(setLabel)"
    }

    public var exerciseHistoryHeadingLabel: String {
        let workoutLabel = performanceCount == 1 ? "workout" : "workouts"
        return "\(performanceCount) \(workoutLabel) · Last \(WorkoutFormatters.historyDate(lastPerformedAt))"
    }

    public var metadataDisplayText: String? {
        guard let equipmentRaw, let primaryMuscleGroupRaw else {
            return nil
        }

        let equipment = ExerciseEquipment(rawValue: equipmentRaw) ?? .other
        let muscleGroup = ExerciseMuscleGroup(rawValue: primaryMuscleGroupRaw) ?? .other
        return "\(equipment.displayName) • \(muscleGroup.displayName)"
    }

    func matches(_ loggedExercise: LoggedExercise) -> Bool {
        if let loggedExerciseID = loggedExercise.exercise?.id {
            return exerciseID == loggedExerciseID
        }

        return snapshotFallbackIdentities.contains(
            ExerciseHistorySnapshotIdentity(loggedExercise: loggedExercise)
        )
    }

    func matches(_ route: ExerciseHistoryRoute) -> Bool {
        if let routeExerciseID = route.exerciseID {
            return exerciseID == routeExerciseID
        }

        return snapshotFallbackIdentities.contains(
            ExerciseHistorySnapshotIdentity(
                name: route.name,
                equipmentRaw: route.equipmentRaw
            )
        )
    }

    static func makeSummaries(
        from sessions: [WorkoutSession],
        ownerTokenIdentifier: String? = nil
    ) -> [ExerciseHistorySummary] {
        makeIndex(
            from: sessions,
            ownerTokenIdentifier: ownerTokenIdentifier
        ).rawSummaries
    }

    public static func makeResolvedHistory(
        from sessions: [WorkoutSession],
        exercises: [Exercise],
        ownerTokenIdentifier: String? = nil
    ) -> ResolvedExerciseHistory {
        makeIndex(
            from: sessions,
            ownerTokenIdentifier: ownerTokenIdentifier
        ).resolved(
            for: ExerciseHistoryVisibilityScope(
                exercises: exercises,
                ownerTokenIdentifier: ownerTokenIdentifier
            )
        )
    }

    static func makeIndex(
        from sessions: [WorkoutSession],
        ownerTokenIdentifier: String? = nil
    ) -> ExerciseHistoryIndex {
        let visible = WorkoutSession.visibleCompletedSessions(from: sessions, ownerTokenIdentifier: ownerTokenIdentifier)
        return makeIndex(from: ExerciseHistoryStoreReader.entries(for: visible) ?? walkedEntries(from: visible))
    }

    /// Reads the entries through the models: exact in every case, but one query
    /// per relationship.
    static func walkedEntries(from visibleSessions: [WorkoutSession]) -> [ExerciseHistoryAggregationEntry] {
        visibleSessions.flatMap { session in
            session.sortedLoggedExercises.compactMap { loggedExercise in
                let completedSetCount = loggedExercise.sortedSets.filter(\.isCompleted).count
                guard completedSetCount > 0 else { return nil }

                return ExerciseHistoryAggregationEntry(
                    session: session,
                    loggedExercise: loggedExercise,
                    completedSetCount: completedSetCount
                )
            }
        }
    }

    /// `entries` in session order, then exercise order within each session.
    static func makeIndex(from entries: [ExerciseHistoryAggregationEntry]) -> ExerciseHistoryIndex {
        var linkedExerciseIDsBySnapshotIdentity: [ExerciseHistorySnapshotIdentity: Set<UUID>] = [:]
        for entry in entries {
            if let exerciseID = entry.linkedExerciseID {
                linkedExerciseIDsBySnapshotIdentity[entry.snapshotIdentity, default: []]
                    .insert(exerciseID)
            }
        }
        let snapshotOwners = linkedExerciseIDsBySnapshotIdentity.compactMapValues { exerciseIDs in
            exerciseIDs.count == 1 ? exerciseIDs.first : nil
        }

        var grouped: [ExerciseHistoryIdentity: ExerciseHistorySummary] = [:]
        var linkedOnlyGrouped: [UUID: ExerciseHistorySummary] = [:]
        var snapshotOnlyGrouped: [ExerciseHistorySnapshotIdentity: ExerciseHistorySummary] = [:]
        for entry in entries {
            let attributedExerciseID = entry.linkedExerciseID
                ?? snapshotOwners[entry.snapshotIdentity]
            let key = attributedExerciseID.map(ExerciseHistoryIdentity.exercise)
                ?? .snapshot(entry.snapshotIdentity)
            let recordsSnapshotFallback = entry.linkedExerciseID == nil
                || snapshotOwners[entry.snapshotIdentity] == attributedExerciseID

            accumulate(
                entry,
                key: key,
                historyID: key.id,
                exerciseID: attributedExerciseID,
                recordsSnapshotFallback: recordsSnapshotFallback,
                in: &grouped
            )

            if let linkedExerciseID = entry.linkedExerciseID {
                accumulate(
                    entry,
                    key: linkedExerciseID,
                    historyID: ExerciseHistoryIdentity.exercise(linkedExerciseID).id,
                    exerciseID: linkedExerciseID,
                    recordsSnapshotFallback: false,
                    in: &linkedOnlyGrouped
                )
            }

            if entry.linkedExerciseID == nil {
                accumulate(
                    entry,
                    key: entry.snapshotIdentity,
                    historyID: entry.snapshotIdentity.id,
                    exerciseID: nil,
                    recordsSnapshotFallback: true,
                    in: &snapshotOnlyGrouped
                )
            }
        }

        return ExerciseHistoryIndex(
            summariesByIdentity: grouped,
            linkedOnlySummariesByExerciseID: linkedOnlyGrouped,
            snapshotOnlySummariesByIdentity: snapshotOnlyGrouped,
            linkedExerciseIDsBySnapshotIdentity: linkedExerciseIDsBySnapshotIdentity
        )
    }

    private static func accumulate<Key: Hashable>(
        _ entry: ExerciseHistoryAggregationEntry,
        key: Key,
        historyID: String,
        exerciseID: UUID?,
        recordsSnapshotFallback: Bool,
        in grouped: inout [Key: ExerciseHistorySummary]
    ) {
        if var existing = grouped[key] {
            existing.completedSetCount += entry.completedSetCount
            existing.performanceSessionIDs.insert(entry.sessionID)
            if recordsSnapshotFallback {
                existing.snapshotFallbackIdentities.insert(entry.snapshotIdentity)
            }
            if entry.startedAt > existing.lastPerformedAt {
                existing.lastPerformedAt = entry.startedAt
                existing.name = entry.name
                existing.equipmentRaw = entry.equipmentRaw
                existing.primaryMuscleGroupRaw = entry.primaryMuscleGroupRaw
            }
            grouped[key] = existing
        } else {
            grouped[key] = ExerciseHistorySummary(
                id: historyID,
                exerciseID: exerciseID,
                name: entry.name,
                equipmentRaw: entry.equipmentRaw,
                primaryMuscleGroupRaw: entry.primaryMuscleGroupRaw,
                lastPerformedAt: entry.startedAt,
                completedSetCount: entry.completedSetCount,
                performanceSessionIDs: [entry.sessionID],
                snapshotFallbackIdentities: recordsSnapshotFallback
                    ? [entry.snapshotIdentity]
                    : []
            )
        }
    }

    static func find(in summaries: [ExerciseHistorySummary], matching route: ExerciseHistoryRoute) -> ExerciseHistorySummary? {
        summaries.first { $0.matches(route) }
    }
}

struct ExerciseHistoryIndex {
    fileprivate let rawSummaries: [ExerciseHistorySummary]

    private let summariesByIdentity: [ExerciseHistoryIdentity: ExerciseHistorySummary]
    private let linkedOnlySummariesByExerciseID: [UUID: ExerciseHistorySummary]
    private let snapshotOnlySummariesByIdentity: [ExerciseHistorySnapshotIdentity: ExerciseHistorySummary]
    private let linkedExerciseIDsBySnapshotIdentity: [ExerciseHistorySnapshotIdentity: Set<UUID>]
    private let snapshotOwners: [ExerciseHistorySnapshotIdentity: UUID]

    fileprivate init(
        summariesByIdentity: [ExerciseHistoryIdentity: ExerciseHistorySummary],
        linkedOnlySummariesByExerciseID: [UUID: ExerciseHistorySummary],
        snapshotOnlySummariesByIdentity: [ExerciseHistorySnapshotIdentity: ExerciseHistorySummary],
        linkedExerciseIDsBySnapshotIdentity: [ExerciseHistorySnapshotIdentity: Set<UUID>]
    ) {
        self.summariesByIdentity = summariesByIdentity
        self.linkedOnlySummariesByExerciseID = linkedOnlySummariesByExerciseID
        self.snapshotOnlySummariesByIdentity = snapshotOnlySummariesByIdentity
        self.linkedExerciseIDsBySnapshotIdentity = linkedExerciseIDsBySnapshotIdentity
        self.snapshotOwners = linkedExerciseIDsBySnapshotIdentity.compactMapValues { exerciseIDs in
            exerciseIDs.count == 1 ? exerciseIDs.first : nil
        }
        self.rawSummaries = Self.sortedSummaries(summariesByIdentity.values)
    }

    func resolved(
        for visibility: ExerciseHistoryVisibilityScope
    ) -> ResolvedExerciseHistory {
        var consumedIdentities: Set<ExerciseHistoryIdentity> = []
        var consumedSnapshotIdentities: Set<ExerciseHistorySnapshotIdentity> = []
        var reconciledByID: [String: ExerciseHistorySummary] = [:]
        var summariesByExerciseID: [UUID: ExerciseHistorySummary] = [:]
        var summariesByVisibleSnapshotIdentity: [
            ExerciseHistorySnapshotIdentity: ExerciseHistorySummary
        ] = [:]

        for exercise in visibility.exercises {
            let resolution = resolution(
                matching: exercise,
                visibility: visibility
            )
            consumedIdentities.formUnion(resolution.consumedIdentities)
            consumedSnapshotIdentities.formUnion(resolution.consumedSnapshotIdentities)
            if let summary = resolution.summary {
                reconciledByID[summary.id] = summary
                summariesByExerciseID[exercise.id] = summary
                if visibility.allowsSnapshotFallback(
                    for: ExerciseHistorySnapshotIdentity(exercise: exercise)
                ) {
                    summariesByVisibleSnapshotIdentity[
                        ExerciseHistorySnapshotIdentity(exercise: exercise)
                    ] = summary
                }
            }
        }

        for (exerciseID, linkedOnlySummary) in linkedOnlySummariesByExerciseID
            where !consumedIdentities.contains(.exercise(exerciseID)) {
            let summary = snapshotOwners.reduce(into: linkedOnlySummary) { result, owner in
                let (snapshotIdentity, ownerExerciseID) = owner
                guard ownerExerciseID == exerciseID,
                      !consumedSnapshotIdentities.contains(snapshotIdentity),
                      let snapshotSummary = snapshotOnlySummariesByIdentity[snapshotIdentity] else {
                    return
                }
                result = Self.merging(result, with: snapshotSummary)
            }
            reconciledByID[summary.id] = summary
            summariesByExerciseID[exerciseID] = summary
        }

        for (snapshotIdentity, summary) in snapshotOnlySummariesByIdentity
            where snapshotOwners[snapshotIdentity] == nil
                && !consumedSnapshotIdentities.contains(snapshotIdentity) {
            reconciledByID[summary.id] = summary
        }

        let summaries = Self.sortedSummaries(reconciledByID.values)
        return ResolvedExerciseHistory(
            exercises: visibility.exercises,
            summaries: summaries,
            summariesByExerciseID: summariesByExerciseID,
            summariesBySnapshotIdentity: Self.makeSnapshotRouteSummaries(
                summaries: summaries,
                summariesByExerciseID: summariesByExerciseID,
                summariesByVisibleSnapshotIdentity: summariesByVisibleSnapshotIdentity,
                linkedExerciseIDsBySnapshotIdentity: linkedExerciseIDsBySnapshotIdentity
            )
        )
    }

    private func resolution(
        matching exercise: Exercise,
        visibility: ExerciseHistoryVisibilityScope
    ) -> ExerciseHistoryResolution {
        let exactIdentity = ExerciseHistoryIdentity.exercise(exercise.id)
        let exactSummary = summariesByIdentity[.exercise(exercise.id)]
        var consumedIdentities: Set<ExerciseHistoryIdentity> = []
        if exactSummary != nil {
            consumedIdentities.insert(exactIdentity)
        }

        let snapshotIdentity = ExerciseHistorySnapshotIdentity(exercise: exercise)
        let hasVisibleLinkedClaim = linkedExerciseIDsBySnapshotIdentity[snapshotIdentity]?
            .contains { visibility.containsExercise(withID: $0) } == true
        guard visibility.allowsSnapshotFallback(for: snapshotIdentity),
              !hasVisibleLinkedClaim,
              let snapshotSummary = snapshotOnlySummariesByIdentity[snapshotIdentity] else {
            return ExerciseHistoryResolution(
                summary: exactSummary,
                consumedIdentities: consumedIdentities,
                consumedSnapshotIdentities: []
            )
        }

        let snapshotHistoryIdentity = ExerciseHistoryIdentity.snapshot(snapshotIdentity)
        if summariesByIdentity[snapshotHistoryIdentity] != nil {
            consumedIdentities.insert(snapshotHistoryIdentity)
        }
        guard let combined = exactSummary else {
            return ExerciseHistoryResolution(
                summary: snapshotSummary,
                consumedIdentities: consumedIdentities,
                consumedSnapshotIdentities: [snapshotIdentity]
            )
        }

        return ExerciseHistoryResolution(
            summary: Self.merging(combined, with: snapshotSummary),
            consumedIdentities: consumedIdentities,
            consumedSnapshotIdentities: [snapshotIdentity]
        )
    }

    private static func merging(
        _ summary: ExerciseHistorySummary,
        with snapshotSummary: ExerciseHistorySummary
    ) -> ExerciseHistorySummary {
        var combined = summary
        combined.completedSetCount += snapshotSummary.completedSetCount
        combined.performanceSessionIDs.formUnion(snapshotSummary.performanceSessionIDs)
        combined.snapshotFallbackIdentities.formUnion(snapshotSummary.snapshotFallbackIdentities)
        if snapshotSummary.lastPerformedAt >= combined.lastPerformedAt {
            combined.lastPerformedAt = snapshotSummary.lastPerformedAt
            combined.name = snapshotSummary.name
            combined.equipmentRaw = snapshotSummary.equipmentRaw
            combined.primaryMuscleGroupRaw = snapshotSummary.primaryMuscleGroupRaw
        }
        return combined
    }

    private static func makeSnapshotRouteSummaries(
        summaries: [ExerciseHistorySummary],
        summariesByExerciseID: [UUID: ExerciseHistorySummary],
        summariesByVisibleSnapshotIdentity: [
            ExerciseHistorySnapshotIdentity: ExerciseHistorySummary
        ],
        linkedExerciseIDsBySnapshotIdentity: [
            ExerciseHistorySnapshotIdentity: Set<UUID>
        ]
    ) -> [ExerciseHistorySnapshotIdentity: ExerciseHistorySummary] {
        var candidatesBySnapshotIdentity: [
            ExerciseHistorySnapshotIdentity: [ExerciseHistorySummary]
        ] = [:]
        for summary in summaries {
            for snapshotIdentity in summary.snapshotFallbackIdentities {
                candidatesBySnapshotIdentity[snapshotIdentity, default: []].append(summary)
            }
        }

        let ambiguousSnapshotIdentities = Set(
            candidatesBySnapshotIdentity.compactMap { snapshotIdentity, candidates in
                candidates.count > 1 ? snapshotIdentity : nil
            }
        )
        var routeSummaries = candidatesBySnapshotIdentity.compactMapValues {
            $0.count == 1 ? $0.first : nil
        }

        for (snapshotIdentity, summary) in summariesByVisibleSnapshotIdentity
            where routeSummaries[snapshotIdentity] == nil
                && !ambiguousSnapshotIdentities.contains(snapshotIdentity) {
            routeSummaries[snapshotIdentity] = summary
        }

        for (snapshotIdentity, exerciseIDs) in linkedExerciseIDsBySnapshotIdentity
            where routeSummaries[snapshotIdentity] == nil
                && !ambiguousSnapshotIdentities.contains(snapshotIdentity)
                && exerciseIDs.count == 1 {
            guard let exerciseID = exerciseIDs.first,
                  let summary = summariesByExerciseID[exerciseID] else {
                continue
            }
            routeSummaries[snapshotIdentity] = summary
        }

        return routeSummaries
    }

    private static func sortedSummaries<S: Sequence>(
        _ summaries: S
    ) -> [ExerciseHistorySummary] where S.Element == ExerciseHistorySummary {
        summaries.sorted { lhs, rhs in
            if lhs.lastPerformedAt != rhs.lastPerformedAt {
                return lhs.lastPerformedAt > rhs.lastPerformedAt
            }

            let nameComparison = lhs.name.localizedStandardCompare(rhs.name)
            if nameComparison != .orderedSame {
                return nameComparison == .orderedAscending
            }

            return lhs.id < rhs.id
        }
    }
}

public struct ResolvedExerciseHistory {
    let exercises: [Exercise]
    public let summaries: [ExerciseHistorySummary]

    private let summariesByExerciseID: [UUID: ExerciseHistorySummary]
    private let summariesBySnapshotIdentity: [ExerciseHistorySnapshotIdentity: ExerciseHistorySummary]

    fileprivate init(
        exercises: [Exercise],
        summaries: [ExerciseHistorySummary],
        summariesByExerciseID: [UUID: ExerciseHistorySummary],
        summariesBySnapshotIdentity: [
            ExerciseHistorySnapshotIdentity: ExerciseHistorySummary
        ]
    ) {
        self.exercises = exercises
        self.summaries = summaries
        self.summariesByExerciseID = summariesByExerciseID
        self.summariesBySnapshotIdentity = summariesBySnapshotIdentity
    }

    public func summary(for exercise: Exercise) -> ExerciseHistorySummary? {
        summariesByExerciseID[exercise.id]
    }

    public func summary(for route: ExerciseHistoryRoute) -> ExerciseHistorySummary? {
        if let exerciseID = route.exerciseID {
            return summariesByExerciseID[exerciseID]
        }

        return summariesBySnapshotIdentity[
            ExerciseHistorySnapshotIdentity(
                name: route.name,
                equipmentRaw: route.equipmentRaw
            )
        ]
    }
}

private struct ExerciseHistoryResolution {
    let summary: ExerciseHistorySummary?
    let consumedIdentities: Set<ExerciseHistoryIdentity>
    let consumedSnapshotIdentities: Set<ExerciseHistorySnapshotIdentity>
}

struct ExerciseHistoryVisibilityScope {
    let exercises: [Exercise]

    private let exerciseIDs: Set<UUID>
    private let exerciseCountBySnapshotIdentity: [ExerciseHistorySnapshotIdentity: Int]

    init(
        exercises: [Exercise],
        ownerTokenIdentifier: String?
    ) {
        let visibleExercises = Exercise.visibleActiveExercises(
            from: exercises,
            ownerTokenIdentifier: ownerTokenIdentifier
        )
        self.exercises = visibleExercises
        self.exerciseIDs = Set(visibleExercises.map(\.id))
        self.exerciseCountBySnapshotIdentity = Dictionary(
            grouping: visibleExercises,
            by: ExerciseHistorySnapshotIdentity.init(exercise:)
        ).mapValues(\.count)
    }

    fileprivate func containsExercise(withID exerciseID: UUID) -> Bool {
        exerciseIDs.contains(exerciseID)
    }

    fileprivate func allowsSnapshotFallback(
        for snapshotIdentity: ExerciseHistorySnapshotIdentity
    ) -> Bool {
        exerciseCountBySnapshotIdentity[snapshotIdentity] == 1
    }
}

/// One logged exercise with a completed set, copied out of the models.
struct ExerciseHistoryAggregationEntry: Equatable {
    let sessionID: UUID
    let startedAt: Date
    let linkedExerciseID: UUID?
    let name: String
    let equipmentRaw: String?
    let primaryMuscleGroupRaw: String?
    let completedSetCount: Int
    let snapshotIdentity: ExerciseHistorySnapshotIdentity

    init(
        sessionID: UUID, startedAt: Date, linkedExerciseID: UUID?, name: String,
        equipmentRaw: String?, primaryMuscleGroupRaw: String?, completedSetCount: Int
    ) {
        self.sessionID = sessionID
        self.startedAt = startedAt
        self.linkedExerciseID = linkedExerciseID
        self.name = name
        self.equipmentRaw = equipmentRaw
        self.primaryMuscleGroupRaw = primaryMuscleGroupRaw
        self.completedSetCount = completedSetCount
        snapshotIdentity = ExerciseHistorySnapshotIdentity(name: name, equipmentRaw: equipmentRaw)
    }

    init(session: WorkoutSession, loggedExercise: LoggedExercise, completedSetCount: Int) {
        self.init(
            sessionID: session.id, startedAt: session.startedAt,
            linkedExerciseID: loggedExercise.exercise?.id,
            name: loggedExercise.exerciseSnapshotName,
            equipmentRaw: loggedExercise.resolvedSnapshotEquipmentRaw,
            primaryMuscleGroupRaw: loggedExercise.resolvedSnapshotPrimaryMuscleGroupRaw,
            completedSetCount: completedSetCount
        )
    }
}

struct ExerciseHistorySnapshotIdentity: Hashable {
    let name: String
    let equipmentRaw: String?

    var id: String {
        "snapshot-\(name)-\(equipmentRaw ?? "unknown")"
    }

    init(name: String, equipmentRaw: String?) {
        self.name = name.lowercased()
        self.equipmentRaw = equipmentRaw?.lowercased()
    }

    init(loggedExercise: LoggedExercise) {
        self.init(
            name: loggedExercise.exerciseSnapshotName,
            equipmentRaw: loggedExercise.resolvedSnapshotEquipmentRaw
        )
    }

    init(exercise: Exercise) {
        self.init(
            name: exercise.name,
            equipmentRaw: exercise.equipmentRaw
        )
    }
}

private enum ExerciseHistoryIdentity: Hashable {
    case exercise(UUID)
    case snapshot(ExerciseHistorySnapshotIdentity)

    var id: String {
        switch self {
        case let .exercise(exerciseID):
            "exercise-\(exerciseID.uuidString)"
        case let .snapshot(snapshotIdentity):
            snapshotIdentity.id
        }
    }
}
