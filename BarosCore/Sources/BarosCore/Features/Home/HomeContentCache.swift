import Foundation

/// Keeps what Home derives from every completed workout. Home stays mounted behind the active workout,
/// so its body runs on every saved set, and deriving this again each time grows with the log.
@MainActor
public final class HomeContentCache {
    public typealias Value = (content: HomeContent, ringWorkouts: [RingWorkout])

    private struct Key: Equatable {
        let ownerTokenIdentifier: String?
        let savedHistoryChangeCount: Int
        let day: Date
    }

    private var key: Key?
    private var sessions: [WorkoutSession] = []
    private var value: Value?
    /// When the next workout ends. Home leaves a workout out until then.
    private var expiry: Date?

    public init() {}

    /// - Parameter savedHistoryChangeCount: must change whenever a completed workout is saved. An edited
    ///   workout is still the same object, so comparing `sessions` finds only added and removed ones.
    public func value(
        sessions: [WorkoutSession],
        ownerTokenIdentifier: String?,
        savedHistoryChangeCount: Int,
        now: Date,
        calendar: Calendar = .current,
        ringWorkouts: (HomeContent) -> [RingWorkout]
    ) -> Value {
        let key = Key(ownerTokenIdentifier: ownerTokenIdentifier, savedHistoryChangeCount: savedHistoryChangeCount,
                      day: calendar.startOfDay(for: now))
        if let value, self.key == key, expiry.map({ now < $0 }) ?? true,
           self.sessions.elementsEqual(sessions, by: { $0 === $1 }) {
            return value
        }
        let content = HomeContent(sessions: sessions, ownerTokenIdentifier: ownerTokenIdentifier, now: now)
        let newValue: Value = (content, ringWorkouts(content))
        self.key = key
        self.sessions = sessions
        value = newValue
        expiry = content.completedSessions.map { $0.endedAt ?? $0.startedAt }.filter { $0 > now }.min()
        return newValue
    }
}
