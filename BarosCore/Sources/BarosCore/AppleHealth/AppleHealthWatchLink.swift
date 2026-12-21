import Foundation

/// A durable command to the Watch writer (ADR 0005, "Durable commands"). It is resent on later passes
/// until the Watch acknowledges it, and the Watch saves only on a `finish` that names its token.
public enum AppleHealthWatchCommand: Codable, Equatable, Sendable {
    case finish(workoutID: UUID, token: UUID, endedAt: Date)
    /// Scoped to a claim token, so a delayed discard for an old claim can't end a newer session.
    case discard(workoutID: UUID, token: UUID)

    public var workoutID: UUID {
        switch self {
        case let .finish(workoutID, _, _), let .discard(workoutID, _): workoutID
        }
    }
}

/// What the Watch reports for a claim, including a failure before the iPhone sends a command.
public enum AppleHealthWatchOutcome: String, Codable, Equatable, Sendable {
    case saved
    case savedWhileLocked
    case discarded
    /// The Watch could not start, keep, or save the session.
    case failed
}

/// Limited to the operation that failed or a known session interruption. Never send HealthKit errors.
public enum AppleHealthWatchFailure: String, CaseIterable, Codable, Error {
    case beginCollection = "begin_collection"
    case addMetadata = "add_metadata"
    case session = "session_failed"
    case anotherWorkout = "another_workout"
    case stopTimedOut = "stop_timed_out"
    case endCollection = "end_collection"
    case finish = "finish_failed"
    case missingSession = "missing_session"
    case unknown = "none"

    /// An unfamiliar diagnostic must not prevent a newer Watch's acknowledgement from settling the claim.
    public init(from decoder: any Decoder) throws {
        let value = try? decoder.singleValueContainer().decode(String.self)
        self = value.flatMap(Self.init(rawValue:)) ?? .unknown
    }
}

/// Pairing and installation are unknown until WatchConnectivity activates.
public enum AppleHealthWatchAvailability: Equatable, Sendable {
    case activating, available, unavailable, activationFailed

    var skipReason: AppleHealthWatchLaunchFailure? {
        switch self {
        case .activating, .available: nil
        case .unavailable: .watchUnavailable
        case .activationFailed: .activationFailed
        }
    }
}

/// Why the Watch app wasn't ready for a claim, so the iPhone records the workout instead.
public enum AppleHealthWatchLaunchFailure: String, CaseIterable, Equatable, Sendable {
    /// Skipped before asking HealthKit to launch the Watch app.
    case watchUnavailable = "skipped_unavailable"
    case activationFailed = "skipped_activation_failed"
    case activationTimedOut = "skipped_activation_timeout"
    /// The Watch's session didn't arrive in time.
    case timedOut = "timed_out"
    /// The system said no session will follow, for example because the Watch is out of range.
    case launchFailed = "launch_failed"
    /// An earlier launch is still unresolved, so no new launch was tried.
    case earlierLaunchUnresolved = "earlier_launch_unresolved"
    /// The workout finished or was discarded during the launch.
    case workoutEnded = "workout_ended"
}

/// The result of launching the Watch app for a workout.
public enum AppleHealthWatchLaunchResult: Equatable, Sendable {
    case ready
    case failed(AppleHealthWatchLaunchFailure)
}

/// The iPhone side of the Baros Watch link. The app implements it with `startWatchApp`, the mirrored
/// workout session, and WatchConnectivity; tests use a fake.
@MainActor
public protocol AppleHealthWatchLinking: AnyObject {
    var availability: AppleHealthWatchAvailability { get }
    /// Launches the Watch app into a workout and waits for its mirrored session to report ready
    /// (`WatchLaunchHandshake`). A failure is definite or timed out, before any claim, so the iPhone records
    /// the workout itself. The reconciler doesn't hold up other Health work while this waits.
    func prepareWatchSession(_ completion: @escaping @MainActor (AppleHealthWatchLaunchResult) -> Void)
    /// The workout ended while `prepareWatchSession` waits: stop waiting, fail, and tell the
    /// Watch to end the session this launch started.
    func cancelLaunch()
    /// Sends the claim that lets the Watch save this workout. Sent only after the ledger names the Watch.
    func sendClaim(workoutID: UUID, startedAt: Date, token: UUID, syncVersion: Int64)
    /// Best-effort delivery over every channel; the reconciler resends until acknowledged.
    func send(_ command: AppleHealthWatchCommand)
}
