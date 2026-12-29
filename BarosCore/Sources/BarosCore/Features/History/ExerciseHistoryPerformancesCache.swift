import Foundation
import SwiftData

/// Loads each exercise's workouts once, so a re-render reads nothing. It never refreshes: make a new
/// one when completed history changes.
@MainActor
public final class ExerciseHistoryPerformancesCache {
    private let sessions: [WorkoutSession]
    private let ownerTokenIdentifier: String?
    private var performancesBySummary: [ExerciseHistorySummary: ExerciseHistoryPerformances] = [:]

    public init(sessions: [WorkoutSession], ownerTokenIdentifier: String?) {
        self.sessions = sessions
        self.ownerTokenIdentifier = ownerTokenIdentifier
    }

    public func performances(
        for summary: ExerciseHistorySummary,
        in context: ModelContext
    ) -> ExerciseHistoryPerformances {
        if let performances = performancesBySummary[summary] {
            return performances
        }
        let performances = (try? ExerciseHistoryPerformances.fetch(
            matching: summary,
            ownerTokenIdentifier: ownerTokenIdentifier,
            in: context
        )) ?? ExerciseHistoryPerformances(
            groups: ExerciseHistorySessionGroup.makeGroups(
                from: sessions,
                matching: summary,
                ownerTokenIdentifier: ownerTokenIdentifier
            ),
            equipmentRaw: summary.equipmentRaw
        )
        performancesBySummary[summary] = performances
        return performances
    }
}
