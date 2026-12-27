import Foundation
import Observation
import SwiftData

/// Keeps the in-workout history sheet's rows between renders, and drops them when a save changes
/// completed history.
@MainActor
@Observable
public final class ExerciseQuickHistoryState {
    public typealias History = (summary: ExerciseHistorySummary, performances: ExerciseHistoryPerformances)
    typealias FetchHistory = (ExerciseHistoryRoute, String?, ModelContext) throws -> History?

    private struct Key: Equatable {
        let route: ExerciseHistoryRoute
        let ownerTokenIdentifier: String?
        let savedHistoryChangeCount: Int
    }

    @ObservationIgnored private let fetchHistory: FetchHistory
    @ObservationIgnored private var loaded: (key: Key, history: History?)?
    private var savedHistoryChangeCount = 0

    public convenience init() {
        self.init(fetchHistory: ExerciseHistoryPerformances.fetch(for:ownerTokenIdentifier:in:))
    }

    init(fetchHistory: @escaping FetchHistory) {
        self.fetchHistory = fetchHistory
    }

    public func history(
        for route: ExerciseHistoryRoute,
        ownerTokenIdentifier: String?,
        in context: ModelContext
    ) -> History? {
        let key = Key(
            route: route,
            ownerTokenIdentifier: ownerTokenIdentifier,
            savedHistoryChangeCount: savedHistoryChangeCount
        )
        if let loaded, loaded.key == key {
            return loaded.history
        }
        do {
            let history = try fetchHistory(route, ownerTokenIdentifier, context)
            loaded = (key, history)
            return history
        } catch {
            return nil
        }
    }

    public func recordSave(_ notification: Notification, in context: ModelContext) {
        if let savedContext = notification.object as? ModelContext,
           savedContext.container !== context.container {
            return
        }
        let changes = ExerciseHistorySaveChanges(PreviousSetsCacheSaveChanges(notification: notification))
        guard changes.affectsCompletedHistory(in: context, includingInserts: true) else { return }
        savedHistoryChangeCount &+= 1
    }
}
