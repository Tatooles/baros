import Foundation
import SwiftData

@Model
public final class WorkoutSession: Identifiable {
    @Attribute(.unique) public var id: UUID
    public var title: String
    public var startedAt: Date
    var endedAt: Date?
    var durationSeconds: Int
    public var notes: String
    var referenceNotes: String?
    public var statusRaw: String
    var sourceRaw: String
    public var sourceSessionID: UUID?
    var sourceTemplateID: UUID? = nil
    var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    /// The server's `updatedAt` for the version this copy descends from: set
    /// when a pull applies the server's version or an upload is stored, and
    /// sent as `baseUpdatedAt`. Nil for a record never synced, and on rows
    /// saved before the field existed.
    var syncBaseUpdatedAt: Double?
    var healthLinkID: UUID?
    public var syncOwnerTokenIdentifier: String? = nil
    @Relationship(deleteRule: .cascade, inverse: \LoggedExercise.session) public var loggedExercises: [LoggedExercise]

    init(
        id: UUID = UUID(),
        title: String,
        startedAt: Date,
        endedAt: Date? = nil,
        durationSeconds: Int = 0,
        notes: String = "",
        status: WorkoutSessionStatus,
        source: WorkoutSource,
        sourceSessionID: UUID? = nil,
        sourceTemplateID: UUID? = nil,
        referenceNotes: String? = nil,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        deletedAt: Date? = nil,
        healthLinkID: UUID? = nil,
        syncOwnerTokenIdentifier: String? = nil,
        loggedExercises: [LoggedExercise] = []
    ) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationSeconds = durationSeconds
        self.notes = notes
        self.referenceNotes = referenceNotes
        self.statusRaw = status.rawValue
        self.sourceRaw = source.rawValue
        self.sourceSessionID = sourceSessionID
        self.sourceTemplateID = sourceTemplateID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.healthLinkID = healthLinkID
        self.syncOwnerTokenIdentifier = syncOwnerTokenIdentifier
        self.loggedExercises = loggedExercises

        for loggedExercise in loggedExercises {
            loggedExercise.session = self
        }
    }

    public var status: WorkoutSessionStatus {
        get { WorkoutSessionStatus(rawValue: statusRaw) ?? .discarded }
        set {
            statusRaw = newValue.rawValue
            touch()
        }
    }

    public var source: WorkoutSource {
        get { WorkoutSource(rawValue: sourceRaw) ?? .blank }
        set {
            sourceRaw = newValue.rawValue
            touch()
        }
    }

    public var isDeleted: Bool {
        deletedAt != nil
    }

    public static let defaultTitle = "Workout"

    public var sortedLoggedExercises: [LoggedExercise] {
        loggedExercises
            .filter { $0.deletedAt == nil }
            .sorted { $0.orderIndex < $1.orderIndex }
    }

    public var visibleExerciseCount: Int {
        sortedLoggedExercises.count
    }

    /// The unfinished workouts, of any owner. Views open during a workout refetch their query on every
    /// save, so they ask for these rows instead of the whole log.
    public static var activeRows: Predicate<WorkoutSession> {
        let active = WorkoutSessionStatus.active.rawValue
        return #Predicate { $0.statusRaw == active }
    }

    public static var completedRows: Predicate<WorkoutSession> {
        let completed = WorkoutSessionStatus.completed.rawValue
        return #Predicate { $0.statusRaw == completed }
    }

    public static func visibleCompletedSessions(
        from sessions: [WorkoutSession],
        ownerTokenIdentifier: String? = nil
    ) -> [WorkoutSession] {
        let visibleCompleted = sessions.filter { session in
            session.status == .completed && !session.isDeleted
        }
        guard let ownerTokenIdentifier else {
            return visibleCompleted.filter { session in
                session.syncOwnerTokenIdentifier == nil
            }
        }

        return visibleCompleted.filter { session in
            session.syncOwnerTokenIdentifier == ownerTokenIdentifier || session.syncOwnerTokenIdentifier == nil
        }
    }

    /// One completed workout by id. The caller still applies `visibleCompletedSessions`.
    public static func completed(id: UUID) -> FetchDescriptor<WorkoutSession> {
        FetchDescriptor(predicate: #Predicate { $0.id == id && $0.statusRaw == "completed" })
    }

    /// The sessions with a row linked to any of the exercises, in no particular
    /// order. Unlinked rows aren't included: they never match a library
    /// exercise's `ExerciseHistoryRoute`.
    public static func sessions(logging exercises: [Exercise], context: ModelContext) throws -> [WorkoutSession] {
        var seen: Set<PersistentIdentifier> = []
        return try exercises.flatMap { exercise in
            var rows = LoggedExercise.linked(toExerciseID: exercise.id)
            rows.relationshipKeyPathsForPrefetching = [\.session]
            return try context.fetch(rows).compactMap(\.session)
        }
        .filter { seen.insert($0.persistentModelID).inserted }
    }

    public static func visibleActiveSessions(
        from sessions: [WorkoutSession],
        ownerTokenIdentifier: String? = nil
    ) -> [WorkoutSession] {
        sessions.filter { session in
            session.status == .active
                && !session.isDeleted
                && (
                    session.syncOwnerTokenIdentifier == ownerTokenIdentifier
                        || (ownerTokenIdentifier != nil && session.syncOwnerTokenIdentifier == nil)
                )
        }
    }

    public func allowsHistoryMutation(ownerTokenIdentifier: String?) -> Bool {
        guard let syncOwnerTokenIdentifier else {
            return true
        }

        return ownerTokenIdentifier == syncOwnerTokenIdentifier
    }

    func effectiveDurationSeconds(now: Date = .now) -> Int {
        if status == .active {
            return max(0, Int(now.timeIntervalSince(startedAt)))
        }

        if durationSeconds > 0 {
            return durationSeconds
        }

        if let endedAt {
            return max(0, Int(endedAt.timeIntervalSince(startedAt)))
        }

        return 0
    }

    public func touch(now: Date = .now) {
        stampEdit(now: now)
    }

    func markDeleted(now: Date = .now) {
        deletedAt = stampEdit(now: now)
    }

    func markDeletedCascade(now: Date = .now) {
        markDeleted(now: now)
        for loggedExercise in loggedExercises {
            loggedExercise.markDeleted(now: now)
            for set in loggedExercise.sets {
                set.markDeleted(now: now)
            }
        }
    }

    func restoreFromDeletion(now: Date = .now) {
        deletedAt = nil
        stampEdit(now: now)
    }
}

extension WorkoutSession: SyncEditStamped {}
