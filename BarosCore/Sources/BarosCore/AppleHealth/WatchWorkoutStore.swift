import Foundation

/// The Watch's answers to recent commands, by claim, so a repeated command gets the same answer and a
/// claim for a workout already answered is refused. Keeps 20 claims and forgets the one first answered
/// longest ago; answering a claim again doesn't move it.
public struct WatchOutcomeMemory: Codable, Equatable, Sendable {
    static let capacity = 20

    struct Entry: Codable, Equatable, Sendable {
        let claim: WatchClaim
        let outcome: AppleHealthWatchOutcome
        /// A retry can be the first answer the phone receives. Older entries lack the stage.
        let failure: AppleHealthWatchFailure?
    }

    /// Oldest first.
    private var entries: [Entry] = []

    func entry(for claim: WatchClaim) -> Entry? {
        entries.first { $0.claim == claim }
    }

    mutating func remember(_ outcome: AppleHealthWatchOutcome, for claim: WatchClaim, failure: AppleHealthWatchFailure? = nil) {
        let entry = Entry(claim: claim, outcome: outcome, failure: failure)
        if let index = entries.firstIndex(where: { $0.claim == claim }) {
            entries[index] = entry
        } else {
            entries.append(entry)
            if entries.count > Self.capacity { entries.removeFirst() }
        }
    }
}

/// Keeps the Watch's claim and recent outcomes across relaunches.
public struct WatchWorkoutStore {
    private static let claimKey = "Baros.Watch.claim"
    private static let outcomesKey = "Baros.Watch.recentOutcomes"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The state a launch starts from.
    public func loadState() -> WatchWorkoutState {
        WatchWorkoutState(
            storedClaim: decoded(WatchClaim.self, forKey: Self.claimKey),
            outcomes: decoded(WatchOutcomeMemory.self, forKey: Self.outcomesKey) ?? WatchOutcomeMemory()
        )
    }

    public func store(_ claim: WatchClaim?) {
        if let claim {
            defaults.set(try? JSONEncoder().encode(claim), forKey: Self.claimKey)
        } else {
            defaults.removeObject(forKey: Self.claimKey)
        }
    }

    public func store(_ outcomes: WatchOutcomeMemory) {
        defaults.set(try? JSONEncoder().encode(outcomes), forKey: Self.outcomesKey)
    }

    private func decoded<Value: Decodable>(_ type: Value.Type, forKey key: String) -> Value? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}
