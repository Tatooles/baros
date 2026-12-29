import Foundation
import SwiftData

@Model
public final class LoggedExercise: Identifiable {
    @Attribute(.unique) public var id: UUID
    public var orderIndex: Int
    public var exerciseSnapshotName: String
    public var exerciseSnapshotEquipmentRaw: String = ExerciseEquipment.other.rawValue
    var exerciseSnapshotPrimaryMuscleGroupRaw: String = ExerciseMuscleGroup.other.rawValue
    var hasSnapshotMetadata: Bool = false
    var trackingMethodRaw: String?
    public var notes: String
    var referenceNotes: String?
    public var sourceLoggedExerciseID: UUID?
    public var supersetGroupID: UUID?
    var hasLocalSupersetChange: Bool = false
    var createdAt: Date
    var updatedAt: Date
    public var deletedAt: Date?
    /// The server's `updatedAt` for the version this copy descends from: set
    /// when a pull applies the server's version or an upload is stored, and
    /// sent as `baseUpdatedAt`. Nil for a record never synced, and on rows
    /// saved before the field existed.
    var syncBaseUpdatedAt: Double?
    public var exercise: Exercise?
    public var session: WorkoutSession?
    @Relationship(deleteRule: .cascade, inverse: \LoggedSet.loggedExercise) public var sets: [LoggedSet]

    init(
        id: UUID = UUID(),
        orderIndex: Int,
        exercise: Exercise? = nil,
        exerciseSnapshotName: String? = nil,
        exerciseSnapshotEquipmentRaw: String? = nil,
        exerciseSnapshotPrimaryMuscleGroupRaw: String? = nil,
        trackingMethod: ExerciseTrackingMethod? = nil,
        notes: String = "",
        referenceNotes: String? = nil,
        sourceLoggedExerciseID: UUID? = nil,
        supersetGroupID: UUID? = nil,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        deletedAt: Date? = nil,
        sets: [LoggedSet] = []
    ) {
        self.id = id
        self.orderIndex = orderIndex
        self.exercise = exercise
        self.exerciseSnapshotName = exerciseSnapshotName ?? exercise?.name ?? "Exercise"
        self.exerciseSnapshotEquipmentRaw = exerciseSnapshotEquipmentRaw ?? exercise?.equipmentRaw ?? ExerciseEquipment.other.rawValue
        self.exerciseSnapshotPrimaryMuscleGroupRaw = exerciseSnapshotPrimaryMuscleGroupRaw ?? exercise?.primaryMuscleGroup.rawValue ?? ExerciseMuscleGroup.other.rawValue
        self.hasSnapshotMetadata = true
        self.trackingMethodRaw = (trackingMethod ?? exercise?.trackingMethod)?.rawValue
        self.notes = notes
        self.referenceNotes = referenceNotes
        self.sourceLoggedExerciseID = sourceLoggedExerciseID
        self.supersetGroupID = supersetGroupID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.sets = sets

        for set in sets {
            set.loggedExercise = self
        }
    }

    public var sortedSets: [LoggedSet] {
        sets
            .filter { !$0.isDeleted }
            .sorted { $0.orderIndex < $1.orderIndex }
    }

    var isDeleted: Bool {
        deletedAt != nil
    }

    public var trackingMethod: ExerciseTrackingMethod {
        ExerciseTrackingMethod(storedRawValue: trackingMethodRaw)
    }

    var resolvedSnapshotEquipmentRaw: String? {
        guard !hasSnapshotMetadata else {
            return exerciseSnapshotEquipmentRaw
        }

        guard exerciseSnapshotEquipmentRaw == ExerciseEquipment.other.rawValue else {
            return exerciseSnapshotEquipmentRaw
        }

        return exercise?.equipmentRaw
    }

    var resolvedSnapshotPrimaryMuscleGroupRaw: String? {
        guard !hasSnapshotMetadata else {
            return exerciseSnapshotPrimaryMuscleGroupRaw
        }

        guard exerciseSnapshotPrimaryMuscleGroupRaw == ExerciseMuscleGroup.other.rawValue else {
            return exerciseSnapshotPrimaryMuscleGroupRaw
        }

        return exercise?.primaryMuscleGroup.rawValue
    }

    public var snapshotEquipment: ExerciseEquipment? {
        guard let resolvedSnapshotEquipmentRaw else { return nil }
        return ExerciseEquipment(rawValue: resolvedSnapshotEquipmentRaw) ?? .other
    }

    var snapshotPrimaryMuscleGroup: ExerciseMuscleGroup? {
        guard let resolvedSnapshotPrimaryMuscleGroupRaw else { return nil }
        return ExerciseMuscleGroup(rawValue: resolvedSnapshotPrimaryMuscleGroupRaw) ?? .other
    }

    public var metadataDisplayText: String? {
        guard let snapshotEquipment, let snapshotPrimaryMuscleGroup else {
            return nil
        }

        return "\(snapshotEquipment.displayName) • \(snapshotPrimaryMuscleGroup.displayName)"
    }

    var effectiveSnapshotEquipmentRaw: String {
        resolvedSnapshotEquipmentRaw ?? ExerciseEquipment.other.rawValue
    }

    var effectiveSnapshotPrimaryMuscleGroupRaw: String {
        resolvedSnapshotPrimaryMuscleGroupRaw ?? ExerciseMuscleGroup.other.rawValue
    }

    /// Every row linked to a library exercise, including tombstones and other
    /// owners' rows. Don't add a `fetchLimit`: SQLite applies it before SwiftData
    /// drops rows with unsaved changes, so a limited fetch can miss a match.
    static func linked(toExerciseID exerciseID: UUID) -> FetchDescriptor<LoggedExercise> {
        FetchDescriptor(predicate: #Predicate { $0.exercise?.id == exerciseID })
    }

    func touch(now: Date = .now) {
        stampEdit(now: now)
        session?.touch(now: now)
    }

    func markDeleted(now: Date = .now) {
        deletedAt = stampEdit(now: now)
    }

    func restoreFromDeletion(now: Date = .now) {
        deletedAt = nil
        stampEdit(now: now)
    }
}

extension LoggedExercise: SyncEditStamped {}
