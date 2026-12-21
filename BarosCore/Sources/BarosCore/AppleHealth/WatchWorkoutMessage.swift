import Foundation

/// Messages between the iPhone and the Baros Watch app about the Watch-owned Health workout
/// (ADR 0005, "Watch writer").
///
/// They travel over the mirrored workout session when it's connected, and the durable ones (claim
/// excepted) also over WatchConnectivity `transferUserInfo`, so a command sent while the Watch is
/// out of range arrives later. Every message is idempotent by workout ID and token.
public enum WatchWorkoutMessage: Codable, Equatable, Sendable {
    /// Watch → iPhone: a freshly launched session is mirrored and waiting for a claim. The start time
    /// lets the iPhone tell this launch from an earlier, abandoned one.
    case readyForClaim(sessionID: UUID, sessionStartedAt: Date)
    /// Watch → iPhone: this launch couldn't start a session (the Watch is busy, or HealthKit refused), so
    /// the iPhone records the workout itself now instead of waiting out its timeout. Sent over
    /// WatchConnectivity `sendMessage`, since there's no mirrored session.
    case launchFailed(attemptedAt: Date)
    /// iPhone → Watch: the iPhone isn't waiting for this session; end it and save nothing.
    /// `isIPhoneRecording` is true when the iPhone gave up on this launch and records the workout itself,
    /// so the Watch says so instead of showing its idle screen. Builds before 1.6 send `nil`.
    case declineClaim(sessionID: UUID, isIPhoneRecording: Bool? = nil)
    /// iPhone → Watch: the iPhone stopped waiting for the launch it requested at `requestedAt`. An unclaimed
    /// session that started between `requestedAt` and `abandonedAt` ends and saves nothing. Sent when no
    /// readiness arrived, so the iPhone has no session ID to decline. `isIPhoneRecording` as for a decline:
    /// false when the workout ended during the launch.
    case abandonLaunch(requestedAt: Date, abandonedAt: Date, isIPhoneRecording: Bool? = nil)
    /// iPhone → Watch: the Watch may save this workout, and only on a `finish` naming `token`. It names
    /// the session that reported ready, so it can't land on another session.
    case claim(workoutID: UUID, startedAt: Date, token: UUID, syncVersion: Int64, sessionID: UUID)
    /// iPhone → Watch: save the workout, or end the session and save nothing.
    case command(AppleHealthWatchCommand)
    /// iPhone → Watch: the Baros workout is still active; keep recording.
    case continueRecording(workoutID: UUID)
    /// iPhone → Watch: display only. Older builds ignore this separate message.
    case rest(WatchRestSnapshot, updatedAt: Date)
    /// Watch → iPhone: the result for this claim. Older builds and replayed answers omit the diagnostic.
    case acknowledged(workoutID: UUID, token: UUID, outcome: AppleHealthWatchOutcome, failure: AppleHealthWatchFailure? = nil)
    /// Watch → iPhone: what should happen to this session (after a relaunch, or from the End button).
    case statusRequest(workoutID: UUID, token: UUID, isEndRequest: Bool)
    /// Watch → iPhone: the latest heart rate for the workout header. Never stored.
    case heartRate(workoutID: UUID, beatsPerMinute: Int, measuredAt: Date)

    public static let userInfoKey = "baros.watchWorkoutMessage"

    /// The wire format's version. Raise it when a change would break an older build's decoding, so that
    /// build reports `unsupportedVersion` instead of failing in some other way.
    static let currentVersion = 1

    public enum DecodingError: Error, Equatable {
        /// A newer build sent it.
        case unsupportedVersion(Int)
        case malformed
    }

    private struct Envelope: Codable {
        let version: Int
        let message: WatchWorkoutMessage
    }

    private struct Header: Decodable {
        let version: Int
    }

    /// Sorted keys, so identical messages encode identically (queued transfers are deduplicated by bytes).
    public func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(Envelope(version: Self.currentVersion, message: self))
    }

    public init(data: Data) throws(DecodingError) {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else { throw .malformed }
        guard header.version >= 1 else { throw .malformed }
        guard header.version <= Self.currentVersion else { throw .unsupportedVersion(header.version) }
        guard let envelope = try? decoder.decode(Envelope.self, from: data) else { throw .malformed }
        self = envelope.message
    }

    /// Messages also queued with `transferUserInfo`, so they survive the other device being away.
    public var isDurable: Bool {
        switch self {
        case .command, .acknowledged: true
        case .readyForClaim, .launchFailed, .declineClaim, .abandonLaunch, .claim, .continueRecording, .statusRequest,
             .heartRate, .rest: false
        }
    }
}
