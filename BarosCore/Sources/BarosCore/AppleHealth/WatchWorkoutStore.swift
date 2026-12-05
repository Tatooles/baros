import Foundation

/// The Watch's answers to recent commands, by claim, so a repeated command gets the same answer and a
/// claim for a workout already answered is refused. Keeps the last 20.
public struct WatchOutcomeMemory: Equatable, Sendable {
    static let capacity = 20

    private var outcomes: [String: AppleHealthWatchOutcome] = [:]

    public init() {}

    init(storedValues: [String: String]) {
        outcomes = storedValues.compactMapValues(AppleHealthWatchOutcome.init(rawValue:))
    }

    var storedValues: [String: String] {
        outcomes.mapValues(\.rawValue)
    }

    func outcome(for claim: WatchClaim) -> AppleHealthWatchOutcome? {
        outcomes[Self.key(claim)]
    }

    mutating func remember(_ outcome: AppleHealthWatchOutcome, for claim: WatchClaim) {
        outcomes[Self.key(claim)] = outcome
        if outcomes.count > Self.capacity, let oldest = outcomes.keys.sorted().first { outcomes.removeValue(forKey: oldest) }
    }

    private static func key(_ claim: WatchClaim) -> String {
        "\(claim.workoutID.uuidString)|\(claim.token.uuidString)"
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
        let claim = defaults.data(forKey: Self.claimKey).flatMap { try? JSONDecoder().decode(WatchClaim.self, from: $0) }
        let outcomes = defaults.dictionary(forKey: Self.outcomesKey) as? [String: String] ?? [:]
        return WatchWorkoutState(storedClaim: claim, outcomes: WatchOutcomeMemory(storedValues: outcomes))
    }

    public func store(_ claim: WatchClaim?) {
        if let claim {
            defaults.set(try? JSONEncoder().encode(claim), forKey: Self.claimKey)
        } else {
            defaults.removeObject(forKey: Self.claimKey)
        }
    }

    public func store(_ outcomes: WatchOutcomeMemory) {
        defaults.set(outcomes.storedValues, forKey: Self.outcomesKey)
    }
}
