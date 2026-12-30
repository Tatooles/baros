import Foundation

/// When Baros may show the Apple Health permission sheet (ADR 0005, "Permissions"). An update can need
/// access that people who already turned the setting on were never asked for. `hasUnfinishedWorkout` is
/// `nil` when the store can't say, which never allows a new ask.
public enum AppleHealthAccessRequest {
    /// Asks people who already save workouts for access added since they answered, at most once per launch
    /// and never during a workout.
    public static func shouldAskForAddedAccess(
        isSettingEnabled: Bool,
        authorization: AppleHealthAuthorization,
        hasUnfinishedWorkout: Bool?,
        hasAskedThisLaunch: Bool
    ) -> Bool {
        isSettingEnabled && authorization == .authorized && hasUnfinishedWorkout == false && !hasAskedThisLaunch
    }

    /// Turning the setting on asks, unless workouts can already be saved and one is in progress: added
    /// access then waits until the workout is over.
    public static func shouldAskWhenTurningOn(
        authorization: AppleHealthAuthorization,
        hasUnfinishedWorkout: Bool?
    ) -> Bool {
        authorization != .authorized || hasUnfinishedWorkout == false
    }
}
