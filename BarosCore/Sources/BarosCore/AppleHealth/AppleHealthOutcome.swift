import Foundation

/// A final Apple Health outcome for one workout, reported so a missing or duplicate Health copy shows up
/// in crash reporting rather than only in user reports. It holds only these enumerated values: never a
/// workout ID, a claim token, a date, a duration, or a health value.
public enum AppleHealthOutcome: Equatable, Sendable {
    case saved(by: Writer, method: SaveMethod, isConfirmed: Bool)
    case abandoned(AbandonReason)
    /// The Watch couldn't start, keep, or save the session after accepting the claim.
    case watchAcknowledgementFailed(AppleHealthWatchFailure)
    /// The Watch writer discarded its session as told, so the workout gets no Health copy.
    case watchAcknowledgementDiscarded
    /// The Watch app wasn't ready for a claim, so the iPhone records the workout itself.
    case watchLaunchFellBack(AppleHealthWatchLaunchFailure)

    public enum Writer: String, CaseIterable, Sendable {
        case iPhone = "iphone"
        case watch
    }

    public enum SaveMethod: String, CaseIterable, Sendable {
        /// The writer's live workout session saved it.
        case liveSession = "live_session"
        /// The offline builder saved it after the live session was lost (ADR 0005, "Fallback write").
        case fallback
        /// A copy from an earlier attempt was already in Health, so it was adopted, not saved again.
        case existingCopy = "existing_copy"
        /// A deleted workout came back (for example by sync), so its copy was saved again.
        case restored
    }

    public enum AbandonReason: String, CaseIterable, Sendable {
        /// The setting was off, or Health write access was missing, when it mattered.
        case writingOff = "writing_off"
        /// The workout was discarded, deleted, or its row removed before a copy was saved.
        case workoutRemoved = "workout_removed"
        /// HealthKit refused for good (for example, access denied mid-save).
        case healthKitRefused = "healthkit_refused"
    }

    public enum Severity: Sendable {
        case info
        case warning
        case error
    }

    /// The outcome's name, as its `outcome` tag.
    public var name: String {
        switch self {
        case .saved: "saved"
        case .abandoned: "abandoned"
        case .watchAcknowledgementFailed: "watch_acknowledgement_failed"
        case .watchAcknowledgementDiscarded: "watch_acknowledgement_discarded"
        case .watchLaunchFellBack: "watch_launch_fell_back"
        }
    }

    /// The outcome's one enumerated detail, as its `detail` tag. `none` when it has none.
    public var detail: String {
        switch self {
        case let .saved(_, method, _): method.rawValue
        case let .abandoned(reason): reason.rawValue
        case let .watchLaunchFellBack(failure): failure.rawValue
        case let .watchAcknowledgementFailed(failure): failure.rawValue
        case .watchAcknowledgementDiscarded: "none"
        }
    }

    /// The device that saved the copy, as its `writer` tag. `none` for an outcome without a copy.
    public var writer: String {
        switch self {
        case let .saved(writer, _, _): writer.rawValue
        case .watchAcknowledgementFailed, .watchAcknowledgementDiscarded: Writer.watch.rawValue
        case .abandoned, .watchLaunchFellBack: "none"
        }
    }

    /// Every tag a report carries. Each value comes from a fixed set.
    public var tags: [String: String] {
        let isConfirmed = if case let .saved(_, _, isConfirmed) = self { isConfirmed ? "true" : "false" } else { "none" }
        return [
            "component": "apple_health",
            "schema_version": "1",
            "outcome": name,
            "writer": writer,
            "detail": detail,
            "save_confirmed": isConfirmed,
        ]
    }

    /// Groups reports by kind, not by workout.
    public var fingerprint: [String] {
        ["baros-apple-health-v1", name, writer, detail]
    }

    public var severity: Severity {
        switch self {
        case .saved(_, _, true), .watchAcknowledgementDiscarded: .info
        case .abandoned(.writingOff), .abandoned(.workoutRemoved), .watchLaunchFellBack(.watchUnavailable): .info
        // A save HealthKit didn't confirm (the phone was locked) is the first place to look for a missing copy.
        case .saved(_, _, false), .watchLaunchFellBack: .warning
        case .abandoned(.healthKitRefused), .watchAcknowledgementFailed: .error
        }
    }

    /// Every value each tag can take, so the Sentry adapter can drop anything else.
    public static let allowedTagValues: [String: Set<String>] = [
        "component": ["apple_health"],
        "schema_version": ["1"],
        "outcome": ["saved", "abandoned", "watch_acknowledgement_failed", "watch_acknowledgement_discarded",
                    "watch_launch_fell_back"],
        "writer": Set(Writer.allCases.map(\.rawValue)).union(["none"]),
        "detail": Set(SaveMethod.allCases.map(\.rawValue) + AbandonReason.allCases.map(\.rawValue)
            + AppleHealthWatchLaunchFailure.allCases.map(\.rawValue)
            + AppleHealthWatchFailure.allCases.map(\.rawValue)).union(["none"]),
        "save_confirmed": ["true", "false", "none"],
    ]
}

/// Receives each final Apple Health outcome. The app sends them to Sentry; tests record them.
@MainActor
public protocol AppleHealthOutcomeReporting: AnyObject {
    func record(_ outcome: AppleHealthOutcome)
}
