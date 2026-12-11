import Foundation

/// A row of a workout's or template's exercise list.
public protocol WorkoutExerciseListMember: Identifiable where ID == UUID {
    /// Rows next to each other that share an id form a superset.
    var supersetGroupID: UUID? { get set }
    /// The library exercise the row stands for, while it links to one.
    var exerciseID: UUID? { get }
}

/// The exercises of a workout or a template, in order, with their supersets.
///
/// The Active Workout, past-workout, and template editors all change their lists
/// through it, so they follow one set of rules:
/// - Reordering, regrouping, and removing leave the supersets tidy: a superset
///   of one is no superset, and one id names one run of rows.
/// - Adding skips exercises already listed and leaves every listed row exactly
///   as it was, so a save that only adds touches no existing row.
public struct WorkoutExerciseList<Member: WorkoutExerciseListMember> {
    public internal(set) var members: [Member]

    public init(_ members: [Member]) {
        self.members = members
    }

    /// Library exercises already listed, which adding skips and the picker leaves out.
    public var exerciseIDs: Set<UUID> {
        Set(members.compactMap(\.exerciseID))
    }

    /// The ids in order, split into supersets and single exercises. Lists with the
    /// same structure show the same thing, whatever their superset ids are, so a
    /// superset that was split and rejoined under a new id is no change.
    public var structure: [[UUID]] {
        SupersetGrouping.blocks(members, groupID: \.supersetGroupID).map { $0.members.map(\.id) }
    }

    /// Takes every row's id in its new order. Each row keeps its superset id, then
    /// supersets are tidied. An order that isn't every row exactly once is ignored.
    public mutating func reorder(_ orderedIDs: [UUID]) {
        let byID = Dictionary(members.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard orderedIDs.count == members.count, Set(orderedIDs) == Set(byID.keys) else { return }
        members = orderedIDs.compactMap { byID[$0] }
        tidySupersets()
    }

    /// Replaces the superset ids, given in the order of `members`, then tidies them.
    public mutating func regroup(_ groupIDs: [UUID?]) {
        guard groupIDs.count == members.count else { return }
        for index in members.indices { members[index].supersetGroupID = groupIDs[index] }
        tidySupersets()
    }

    public mutating func remove(_ ids: Set<UUID>) {
        members.removeAll { ids.contains($0.id) }
        tidySupersets()
    }

    /// Adds a picker selection after the last row, in tap order, skipping exercises
    /// already listed. Adding as a superset groups the new rows when there are at
    /// least two. Returns the new rows.
    @discardableResult
    public mutating func append(
        _ exercises: [Exercise],
        asSuperset: Bool = false,
        makeMember: (_ exercise: Exercise, _ supersetGroupID: UUID?) -> Member
    ) -> [Member] {
        var listed = exerciseIDs
        let picks = exercises.filter { listed.insert($0.id).inserted }
        let group = SupersetGrouping.groupForAdding(picks.count, asSuperset: asSuperset)
        let added = picks.map { makeMember($0, group) }
        members += added
        return added
    }

    /// Puts a new row in place of one, keeping its position and superset.
    public mutating func replace(_ id: UUID, with makeMember: (_ supersetGroupID: UUID?) -> Member) {
        guard let index = members.firstIndex(where: { $0.id == id }) else { return }
        members[index] = makeMember(members[index].supersetGroupID)
    }

    /// Applies one exercise-menu superset action to a row.
    public mutating func changeSuperset(_ change: ActiveWorkoutEngine.SupersetChange, forID id: UUID) {
        guard let index = members.firstIndex(where: { $0.id == id }) else { return }
        let groupIDs = members.map(\.supersetGroupID)
        switch change {
        case .joinPrevious:
            regroup(SupersetGrouping.linking(groupIDs, index, with: index - 1))
        case .joinNext:
            regroup(SupersetGrouping.linking(groupIDs, index, with: index + 1))
        case .remove:
            regroup(SupersetGrouping.removing(groupIDs, at: index))
        }
    }

    private mutating func tidySupersets() {
        let normalized = SupersetGrouping.normalized(members.map(\.supersetGroupID))
        for index in members.indices where members[index].supersetGroupID != normalized[index] {
            members[index].supersetGroupID = normalized[index]
        }
    }
}

extension WorkoutExerciseList: Equatable where Member: Equatable {}

/// A draft one exercise list sheet edits: the Active Workout's, a past workout's, or a template's.
public protocol ExerciseListDraft {
    associatedtype Member: WorkoutExerciseListMember
    var list: WorkoutExerciseList<Member> { get set }
    /// Whether the draft holds edits the opened one doesn't, so closing the sheet asks first.
    func differs(from opened: Self) -> Bool
}

extension ExerciseListDraft {
    /// An edit that was undone, or a superset split and rejoined under a new id,
    /// leaves the same structure, so there is nothing to discard.
    public func differs(from opened: Self) -> Bool {
        list.structure != opened.list.structure
    }
}

extension WorkoutExerciseListDraft: ExerciseListDraft {}
extension CompletedWorkoutEditDraft: ExerciseListDraft {}

extension WorkoutTemplateDraft: ExerciseListDraft {
    /// A template's name is one of its edits.
    public func differs(from opened: Self) -> Bool {
        name != opened.name || list.structure != opened.list.structure
    }
}

/// The finished workouts a newly added exercise takes its starting sets from. Each
/// editor passes its own window: an active workout looks at every finished
/// workout, and a past workout only at the ones before it.
public struct WorkoutExerciseListHistory {
    private let sessions: [WorkoutSession]
    private let ownerTokenIdentifier: String?

    public init(_ sessions: [WorkoutSession], ownerTokenIdentifier: String?) {
        self.sessions = sessions
        self.ownerTokenIdentifier = ownerTokenIdentifier
    }

    /// Only workouts that started before the given one, which is left out.
    init(_ sessions: [WorkoutSession], before sessionID: UUID, startedAt: Date, ownerTokenIdentifier: String?) {
        self.init(
            sessions.filter { $0.id != sessionID && $0.startedAt < startedAt },
            ownerTokenIdentifier: ownerTokenIdentifier
        )
    }

    /// The set kinds of the exercise's last completed performance in the window,
    /// or a single working set when there is none.
    public func startingSetKinds(for exercise: Exercise) -> [SetKind] {
        let kinds = PreviousSetPerformance.lastCompletedSetKinds(
            for: ExerciseHistoryRoute(exerciseID: exercise.id, name: exercise.name, equipmentRaw: exercise.equipmentRaw),
            in: sessions,
            ownerTokenIdentifier: ownerTokenIdentifier
        )
        return kinds.isEmpty ? [.working] : kinds
    }
}
