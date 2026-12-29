import Foundation

/// Remembers which exercises are collapsed in the Active Workout, on this device only.
///
/// It keeps one record, for the last workout that saved one, because the app allows one Active
/// Workout at a time. The record names its session, so another workout, or another owner's, never
/// reads it.
public struct WorkoutExerciseCollapseStore {
    static let standardKey = "Baros.ActiveWorkout.exerciseCollapse"

    private struct Record: Codable {
        let sessionID: UUID
        let state: WorkoutExerciseCollapseState
    }

    private let defaults: UserDefaults?

    /// Without `defaults`, the store remembers nothing.
    public init(defaults: UserDefaults?) {
        self.defaults = defaults
    }

    public func state(for sessionID: UUID) -> WorkoutExerciseCollapseState {
        guard let record, record.sessionID == sessionID else { return WorkoutExerciseCollapseState() }
        return record.state
    }

    public func save(_ state: WorkoutExerciseCollapseState, for sessionID: UUID) {
        // Nothing to remember must not replace another workout's record.
        guard state != WorkoutExerciseCollapseState() else { return clear(sessionID: sessionID) }
        guard let data = try? JSONEncoder().encode(Record(sessionID: sessionID, state: state)) else { return }
        defaults?.set(data, forKey: Self.standardKey)
    }

    func clear(sessionID: UUID) {
        if record?.sessionID == sessionID { clear() }
    }

    func clear() {
        defaults?.removeObject(forKey: Self.standardKey)
    }

    /// An emptied log has no earlier workout to restore, but seeded fixtures reuse their session IDs.
    public static func resetForUITestingIfRequested(arguments: [String], defaults: UserDefaults = .standard) {
        guard arguments.contains("--uitest-in-memory-store")
            || arguments.contains("--uitest-reset-persistent-store") else {
            return
        }

        WorkoutExerciseCollapseStore(defaults: defaults).clear()
    }

    private var record: Record? {
        defaults?.data(forKey: Self.standardKey).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
    }
}
