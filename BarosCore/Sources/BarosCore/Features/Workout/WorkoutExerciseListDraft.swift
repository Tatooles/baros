import Foundation

public struct WorkoutExerciseListSnapshot: Equatable {
    struct SetState: Equatable {
        let id: UUID
        let orderIndex: Int
        let weight: Double?
        let reps: Int?
        let durationSeconds: Int?
        let rpe: Double?
        let isCompleted: Bool
        let completedAt: Date?
        let kind: String
        let notes: String
        let updatedAt: Date

        init(_ set: LoggedSet) {
            id = set.id
            orderIndex = set.orderIndex
            weight = set.weight
            reps = set.reps
            durationSeconds = set.durationSeconds
            rpe = set.rpe
            isCompleted = set.isCompleted
            completedAt = set.completedAt
            kind = set.kindRaw
            notes = set.notes
            updatedAt = set.updatedAt
        }

        var hasLoggedValues: Bool { isCompleted || weight != nil || reps != nil || durationSeconds != nil || rpe != nil }
    }

    public struct ExerciseState: Identifiable, Equatable {
        public let id: UUID
        public let name: String
        public let metadata: String?
        let orderIndex: Int
        let notes: String
        let referenceNotes: String?
        public let supersetGroupID: UUID?
        let updatedAt: Date
        let sets: [SetState]

        init(_ exercise: LoggedExercise) {
            id = exercise.id
            name = exercise.exerciseSnapshotName
            metadata = exercise.metadataDisplayText
            orderIndex = exercise.orderIndex
            notes = exercise.notes
            referenceNotes = exercise.referenceNotes
            supersetGroupID = exercise.supersetGroupID
            updatedAt = exercise.updatedAt
            sets = exercise.sortedSets.map(SetState.init)
        }

        public var loggedSetCount: Int { sets.filter(\.hasLoggedValues).count }
    }

    let sessionID: UUID
    let owner: String?
    let status: String
    let deletedAt: Date?
    let exercises: [ExerciseState]

    public init(session: WorkoutSession) {
        sessionID = session.id
        owner = session.syncOwnerTokenIdentifier
        status = session.statusRaw
        deletedAt = session.deletedAt
        exercises = session.sortedLoggedExercises.map(ExerciseState.init)
    }
}

public struct WorkoutExerciseListDraft {
    public struct Addition {
        public let id = UUID()
        public let exercise: Exercise
        var initialSetKinds: [SetKind] = [.working]
    }

    /// An exercise in the draft: one already in the workout, or one this edit adds.
    public struct Row: WorkoutExerciseListMember, ReorderListExercise {
        public let id: UUID
        public let name: String
        public let metadata: String?
        public let exerciseID: UUID?
        public var supersetGroupID: UUID?
        /// What this edit adds; nil for an exercise already in the workout.
        let addition: Addition?
        let progressText: String

        init(_ exercise: WorkoutExerciseListSnapshot.ExerciseState, exerciseID: UUID?) {
            id = exercise.id
            name = exercise.name
            metadata = exercise.metadata
            self.exerciseID = exerciseID
            supersetGroupID = exercise.supersetGroupID
            addition = nil
            progressText = "\(exercise.sets.filter(\.isCompleted).count)/\(exercise.sets.count) sets"
        }

        init(_ addition: Addition, supersetGroupID: UUID?) {
            id = addition.id
            name = addition.exercise.name
            metadata = addition.exercise.metadataDisplayText
            exerciseID = addition.exercise.id
            self.supersetGroupID = supersetGroupID
            self.addition = addition
            progressText = "0/\(addition.initialSetKinds.count) sets"
        }

        public var isNew: Bool { addition != nil }
        public var trailingDetail: String? { progressText }
        public var accessibilityValue: String {
            [metadata, isNew ? "New" : nil, progressText].compactMap { $0 }.joined(separator: ", ")
        }
    }

    public let baseline: WorkoutExerciseListSnapshot
    public var list: WorkoutExerciseList<Row>
    private let baselineStructure: [[UUID]]

    public init(session: WorkoutSession) {
        baseline = WorkoutExerciseListSnapshot(session: session)
        list = WorkoutExerciseList(zip(baseline.exercises, session.sortedLoggedExercises).map {
            Row($0, exerciseID: $1.exercise?.id)
        })
        baselineStructure = list.structure
    }

    public var exercises: [Row] { list.members }
    public var orderedIDs: [UUID] { list.members.map(\.id) }
    public var supersetGroupIDs: [UUID: UUID] {
        list.members.reduce(into: [:]) { $0[$1.id] = $1.supersetGroupID }
    }
    public var additions: [Addition] { list.members.compactMap(\.addition) }

    /// Whether saving would change the workout: its exercises, their order, or its supersets.
    public var hasChanges: Bool {
        list.structure != baselineStructure
    }

    /// Sets with entered values that saving would delete, and how many removed
    /// exercises they come from.
    public var pendingSetLoss: (sets: Int, exercises: Int) {
        let lossy = removedExercises.filter { $0.loggedSetCount > 0 }
        return (lossy.reduce(0) { $0 + $1.loggedSetCount }, lossy.count)
    }

    /// The removed exercises whose entered sets saving would delete.
    public var lossyRemovedExerciseNames: [String] {
        removedExercises.filter { $0.loggedSetCount > 0 }.map(\.name)
    }

    var removedExercises: [WorkoutExerciseListSnapshot.ExerciseState] {
        let remaining = Set(orderedIDs)
        return baseline.exercises.filter { !remaining.contains($0.id) }
    }

    /// Adds a picker selection. Each new exercise starts with the set kinds of its
    /// last performance in `history`, or one working set without one.
    public mutating func append(
        _ exercises: [Exercise],
        asSuperset: Bool = false,
        history: WorkoutExerciseListHistory? = nil
    ) {
        list.append(exercises, asSuperset: asSuperset) { exercise, group in
            Row(
                Addition(exercise: exercise, initialSetKinds: history?.startingSetKinds(for: exercise) ?? [.working]),
                supersetGroupID: group
            )
        }
    }
}
