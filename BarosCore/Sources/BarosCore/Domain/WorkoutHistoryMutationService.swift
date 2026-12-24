import Foundation
import SwiftData

enum WorkoutHistoryMutationError: LocalizedError, Equatable {
    case cannotEditWorkout
    case ownerMismatch
    case ownerlessBootstrapBlocked
    case invalidWorkoutDate
    case missingLoggedExercise
    case missingLoggedSet
    case unavailableExercise
    case editConflict

    var errorDescription: String? {
        switch self {
        case .cannotEditWorkout:
            return "Only completed workouts can be edited."
        case .ownerMismatch:
            return "This workout belongs to a different signed-in account."
        case .ownerlessBootstrapBlocked:
            return "This workout cannot be safely claimed for the current account."
        case .invalidWorkoutDate:
            return "Choose today or an earlier date."
        case .missingLoggedExercise:
            return "One of the edited exercises no longer exists."
        case .missingLoggedSet:
            return "One of the edited sets no longer exists."
        case .unavailableExercise:
            return "One of the added exercises is no longer in your exercise library."
        case .editConflict:
            return "This workout changed while you were editing it. Cancel and reopen Edit to review the latest values, then make your correction again."
        }
    }
}

public struct CompletedWorkoutEditDraft {
    public var title: String
    public var notes: String
    public var durationSeconds: Int
    public var date: Date {
        didSet {
            if !calendar.isDate(date, inSameDayAs: oldValue) {
                didEditDate = true
            }
        }
    }
    private(set) var didEditDate = false
    /// In display order. Removing an exercise drops it from this list.
    public var exercises: [CompletedWorkoutEditExerciseDraft]
    public let calendar: Calendar
    private let sessionID: UUID
    private let originalExercises: [CompletedWorkoutEditExerciseDraft]
    private let originalStructure: [[UUID]]
    private let originalStartedAt: Date
    private let originalTitle: String
    private let originalNotes: String
    private let originalDurationSeconds: Int

    public init(session: WorkoutSession, calendar: Calendar = .current) {
        title = session.title
        notes = session.notes
        durationSeconds = session.effectiveDurationSeconds()
        originalTitle = title
        originalNotes = notes
        originalDurationSeconds = durationSeconds
        self.calendar = calendar
        sessionID = session.id
        originalStartedAt = session.startedAt
        date = calendar.startOfDay(for: session.startedAt)
        exercises = session.sortedLoggedExercises.map(CompletedWorkoutEditExerciseDraft.init(loggedExercise:))
        originalExercises = exercises
        originalStructure = Self.structure(of: session.sortedLoggedExercises, groupID: \.supersetGroupID)
    }

    public mutating func prepareTitleForSave() {
        guard title != originalTitle else { return }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        title = trimmedTitle.isEmpty ? WorkoutSession.defaultTitle : trimmedTitle
    }

    fileprivate func mergingSavedChanges(from session: WorkoutSession) throws -> Self {
        var merged = self
        merged.title = try mergedHistoryValue(original: originalTitle, edited: title, saved: session.title)
        merged.notes = try mergedHistoryValue(original: originalNotes, edited: notes, saved: session.notes)
        merged.durationSeconds = try mergedHistoryValue(
            original: originalDurationSeconds, edited: durationSeconds, saved: session.effectiveDurationSeconds()
        )
        let savedExercises = Dictionary(uniqueKeysWithValues: session.sortedLoggedExercises.map { ($0.id, $0) })
        merged.exercises = try exercises.map { exercise in
            guard !exercise.isNew else { return exercise }
            guard let saved = savedExercises[exercise.id] else {
                throw WorkoutHistoryMutationError.missingLoggedExercise
            }
            return try exercise.mergingSavedChanges(from: saved)
        }
        // A removed or swapped exercise takes its saved sets and note with it,
        // so they must still be the ones this edit opened with.
        let keptIDs = Set(exercises.map(\.id))
        for removed in originalExercises where !keptIDs.contains(removed.id) {
            guard let saved = savedExercises[removed.id], removed.matchesSaved(saved) else {
                throw WorkoutHistoryMutationError.editConflict
            }
        }
        // A changed list replaces the saved order and grouping, so it needs the
        // list it was edited from. An unchanged list follows the saved one.
        if hasStructureChange,
           Self.structure(of: session.sortedLoggedExercises, groupID: \.supersetGroupID) != originalStructure {
            throw WorkoutHistoryMutationError.editConflict
        }
        return merged
    }

    // MARK: - Exercise list

    /// Whether exercises were added, removed, reordered, or regrouped.
    public var hasStructureChange: Bool {
        Self.structure(of: exercises, groupID: \.supersetGroupID) != originalStructure
    }

    /// Library exercises already in the workout, which the picker leaves out.
    public var exerciseIDs: Set<UUID> {
        Set(exercises.compactMap(\.exerciseID))
    }

    /// Appends a picker selection in tap order, skipping exercises already in
    /// the workout. Each one gets a blank row per set of its last performance
    /// before this workout, as an active workout does.
    public mutating func appendExercises(
        _ selection: [Exercise],
        asSuperset: Bool = false,
        history: [WorkoutSession] = [],
        ownerTokenIdentifier: String? = nil
    ) {
        var seen = exerciseIDs
        let additions = selection.filter { seen.insert($0.id).inserted }
        guard !additions.isEmpty else { return }
        let group = SupersetGrouping.groupForAdding(additions.count, asSuperset: asSuperset)
        exercises += additions.map { exercise in
            CompletedWorkoutEditExerciseDraft(
                adding: exercise,
                setKinds: initialSetKinds(for: exercise, history: history, ownerTokenIdentifier: ownerTokenIdentifier),
                supersetGroupID: group
            )
        }
    }

    public mutating func removeExercises(_ ids: Set<UUID>) {
        exercises.removeAll { ids.contains($0.id) }
        normalizeSupersets()
    }

    /// Takes every exercise's id in its new order.
    public mutating func reorderExercises(_ orderedIDs: [UUID]) {
        let byID = Dictionary(uniqueKeysWithValues: exercises.map { ($0.id, $0) })
        guard orderedIDs.count == byID.count, Set(orderedIDs) == Set(byID.keys) else { return }
        exercises = orderedIDs.compactMap { byID[$0] }
        normalizeSupersets()
    }

    /// Replaces the superset ids, given in the order of `exercises`.
    public mutating func regroup(_ groupIDs: [UUID?]) {
        guard groupIDs.count == exercises.count else { return }
        for index in exercises.indices { exercises[index].supersetGroupID = groupIDs[index] }
        normalizeSupersets()
    }

    /// Applies one exercise-menu superset action.
    public mutating func changeSuperset(_ change: ActiveWorkoutEngine.SupersetChange, forExerciseID id: UUID) {
        guard let index = exercises.firstIndex(where: { $0.id == id }) else { return }
        let groupIDs = exercises.map(\.supersetGroupID)
        switch change {
        case .joinPrevious:
            regroup(SupersetGrouping.linking(groupIDs, index, with: index - 1))
        case .joinNext:
            regroup(SupersetGrouping.linking(groupIDs, index, with: index + 1))
        case .remove:
            regroup(SupersetGrouping.removing(groupIDs, at: index))
        }
    }

    /// Replaces an exercise, its sets, and its note, keeping its place and
    /// superset. As in an active workout, the replacement may already appear
    /// elsewhere in the workout.
    public mutating func swapExercise(
        id: UUID,
        with exercise: Exercise,
        history: [WorkoutSession] = [],
        ownerTokenIdentifier: String? = nil
    ) {
        guard let index = exercises.firstIndex(where: { $0.id == id }),
              exercises[index].exerciseID != exercise.id
        else { return }
        exercises[index] = CompletedWorkoutEditExerciseDraft(
            adding: exercise,
            setKinds: initialSetKinds(for: exercise, history: history, ownerTokenIdentifier: ownerTokenIdentifier),
            supersetGroupID: exercises[index].supersetGroupID
        )
    }

    // MARK: - Sets

    /// Adds a blank row after an exercise's last set and returns the row's id.
    /// The row continues the kind of the row above it, as in an active workout.
    @discardableResult
    public mutating func addSet(toExercise exerciseID: UUID) -> UUID? {
        guard let index = exercises.firstIndex(where: { $0.id == exerciseID }) else { return nil }
        let row = CompletedWorkoutEditSetDraft(kind: exercises[index].visibleSets.last?.kind ?? .working)
        exercises[index].sets.append(row)
        return row.id
    }

    /// Removes a set row. A row added in this edit leaves the draft; a saved set
    /// stays, marked removed, so saving deletes it.
    public mutating func removeSet(_ id: UUID) {
        for exerciseIndex in exercises.indices {
            guard let setIndex = exercises[exerciseIndex].sets.firstIndex(where: { $0.id == id }) else { continue }
            if exercises[exerciseIndex].sets[setIndex].isNew {
                exercises[exerciseIndex].sets.remove(at: setIndex)
            } else {
                exercises[exerciseIndex].sets[setIndex].isRemoved = true
            }
            return
        }
    }

    /// The set kinds of the exercise's last performance before this workout,
    /// or a single working set when there is none.
    func initialSetKinds(
        for exercise: Exercise,
        history: [WorkoutSession],
        ownerTokenIdentifier: String?
    ) -> [SetKind] {
        let earlier = history.filter { $0.id != sessionID && $0.startedAt < originalStartedAt }
        let kinds = PreviousSetPerformance.lastCompletedSetKinds(
            for: ExerciseHistoryRoute(exerciseID: exercise.id, name: exercise.name, equipmentRaw: exercise.equipmentRaw),
            in: earlier,
            ownerTokenIdentifier: ownerTokenIdentifier
        )
        return kinds.isEmpty ? [.working] : kinds
    }

    private mutating func normalizeSupersets() {
        let normalized = SupersetGrouping.normalized(exercises.map(\.supersetGroupID))
        for index in exercises.indices { exercises[index].supersetGroupID = normalized[index] }
    }

    /// The exercise ids in order, split into supersets and single exercises.
    /// Comparing runs rather than raw ids ignores a superset that was split and
    /// rejoined under a new id.
    private static func structure<Member: Identifiable>(
        of members: [Member],
        groupID: (Member) -> UUID?
    ) -> [[UUID]] where Member.ID == UUID {
        SupersetGrouping.blocks(members, groupID: groupID).map { $0.members.map(\.id) }
    }

    var hasDateChange: Bool {
        !calendar.isDate(date, inSameDayAs: originalStartedAt)
    }

    func resolvedStartedAt(now: Date) throws -> Date {
        guard hasDateChange else {
            return originalStartedAt
        }

        guard calendar.compare(date, to: now, toGranularity: .day) != .orderedDescending else {
            throw WorkoutHistoryMutationError.invalidWorkoutDate
        }

        let time = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: originalStartedAt)
        guard let hour = time.hour,
              let minute = time.minute,
              let second = time.second
        else {
            throw WorkoutHistoryMutationError.invalidWorkoutDate
        }
        var selectedDay = calendar.dateComponents([.era, .year, .month, .day, .isLeapMonth], from: date)
        selectedDay.hour = hour
        selectedDay.minute = minute
        selectedDay.second = second
        guard let resolvedSecond = calendar.date(from: selectedDay) else {
            throw WorkoutHistoryMutationError.invalidWorkoutDate
        }

        let resolved = resolvedSecond.addingTimeInterval(
            TimeInterval(time.nanosecond ?? 0) / 1_000_000_000
        )
        guard calendar.isDate(resolved, inSameDayAs: date) else {
            throw WorkoutHistoryMutationError.invalidWorkoutDate
        }
        return resolved
    }
}

public struct CompletedWorkoutEditExerciseDraft: Identifiable {
    public let id: UUID
    public let exerciseSnapshotName: String
    public let metadataDisplayText: String?
    public let trackingMethod: ExerciseTrackingMethod
    /// The library exercise, when the logged exercise still links to one.
    public let exerciseID: UUID?
    let muscleGroup: ExerciseMuscleGroup?
    public var notes: String
    public var sets: [CompletedWorkoutEditSetDraft]
    public internal(set) var supersetGroupID: UUID?
    /// The library exercise this edit adds; nil for an exercise already saved.
    let addedExercise: Exercise?
    private let originalNotes: String

    init(loggedExercise: LoggedExercise) {
        id = loggedExercise.id
        trackingMethod = loggedExercise.trackingMethod
        exerciseSnapshotName = loggedExercise.exerciseSnapshotName
        metadataDisplayText = loggedExercise.metadataDisplayText
        exerciseID = loggedExercise.exercise?.id
        muscleGroup = loggedExercise.exercise?.primaryMuscleGroup ?? loggedExercise.snapshotPrimaryMuscleGroup
        notes = loggedExercise.notes
        originalNotes = notes
        sets = loggedExercise.sortedSets.map(CompletedWorkoutEditSetDraft.init(set:))
        supersetGroupID = loggedExercise.supersetGroupID
        addedExercise = nil
    }

    init(adding exercise: Exercise, setKinds: [SetKind], supersetGroupID: UUID?) {
        id = UUID()
        trackingMethod = exercise.trackingMethod
        exerciseSnapshotName = exercise.name
        metadataDisplayText = exercise.metadataDisplayText
        exerciseID = exercise.id
        muscleGroup = exercise.primaryMuscleGroup
        notes = ""
        originalNotes = ""
        sets = setKinds.map { CompletedWorkoutEditSetDraft(kind: $0) }
        self.supersetGroupID = supersetGroupID
        addedExercise = exercise
    }

    /// Added in this edit and not yet saved.
    public var isNew: Bool { addedExercise != nil }

    /// The rows the edit shows, in order: every row but removed saved sets.
    public var visibleSets: [CompletedWorkoutEditSetDraft] { sets.filter { !$0.isRemoved } }

    /// Whether the saved exercise still has the note and sets this draft opened with.
    fileprivate func matchesSaved(_ exercise: LoggedExercise) -> Bool {
        let savedSets = exercise.sortedSets
        return exercise.notes == originalNotes
            && savedSets.map(\.id) == sets.compactMap(\.savedID)
            && zip(sets, savedSets).allSatisfy { $0.matchesSaved($1) }
    }

    fileprivate func mergingSavedChanges(from exercise: LoggedExercise) throws -> Self {
        var merged = self
        merged.notes = try mergedHistoryValue(original: originalNotes, edited: notes, saved: exercise.notes)
        let savedSets = Dictionary(uniqueKeysWithValues: exercise.sortedSets.map { ($0.id, $0) })
        merged.sets = try sets.map { set in
            guard let savedID = set.savedID else { return set }
            guard let saved = savedSets[savedID] else { throw WorkoutHistoryMutationError.missingLoggedSet }
            return try set.mergingSavedChanges(from: saved)
        }
        return merged
    }
}

extension CompletedWorkoutEditExerciseDraft: ReorderListExercise {
    public var name: String { exerciseSnapshotName }
    public var metadata: String? { metadataDisplayText }
    public var trailingDetail: String? { progressText }
    public var accessibilityValue: String {
        [metadata, isNew ? "New" : nil, progressText].compactMap { $0 }.joined(separator: ", ")
    }

    private var progressText: String {
        "\(visibleSets.filter(\.isCompleted).count)/\(visibleSets.count) sets"
    }
}

public struct CompletedWorkoutEditSetDraft: Identifiable {
    /// The row, stable while the edit is open, so focus and typed text stay with
    /// it when a row above it goes. It is never saved.
    public let id = UUID()
    /// The saved set this row edits; nil for a row added in this edit.
    let savedID: UUID?
    public var weight: Double?
    public var reps: Int?
    public var durationSeconds: Int?
    public var rpe: Double?
    public internal(set) var kind: SetKind
    public var isCompleted: Bool
    var completedAt: Date?
    var notes: String
    /// A saved set this edit removes. Saving deletes it.
    public internal(set) var isRemoved: Bool
    private let originalValues: CompletedWorkoutEditSetValues?

    init(set: LoggedSet) {
        savedID = set.id
        weight = WorkoutNumericInputPolicy.validatedWeight(set.weight)
        reps = WorkoutNumericInputPolicy.validatedReps(set.reps)
        durationSeconds = WorkoutNumericInputPolicy.validatedDuration(set.durationSeconds)
        rpe = WorkoutNumericInputPolicy.validatedRPE(set.rpe)
        kind = set.kind
        isCompleted = set.isCompleted
        completedAt = set.completedAt
        notes = set.notes
        isRemoved = false
        originalValues = CompletedWorkoutEditSetValues(set: set)
    }

    /// A row added in this edit. The app adds one through
    /// `CompletedWorkoutEditDraft.addSet(toExercise:)`; tests may fill it here.
    init(
        weight: Double? = nil,
        reps: Int? = nil,
        durationSeconds: Int? = nil,
        rpe: Double? = nil,
        kind: SetKind = .working,
        isCompleted: Bool = false,
        completedAt: Date? = nil,
        notes: String = ""
    ) {
        savedID = nil
        self.weight = weight
        self.reps = reps
        self.durationSeconds = durationSeconds
        self.rpe = rpe
        self.kind = kind
        self.isCompleted = isCompleted
        self.completedAt = completedAt
        self.notes = notes
        isRemoved = false
        originalValues = nil
    }

    /// Added in this edit and not yet saved.
    var isNew: Bool { savedID == nil }

    var hasLoggedValues: Bool {
        isCompleted || weight != nil || reps != nil || durationSeconds != nil || rpe != nil
    }

    fileprivate func matchesSaved(_ set: LoggedSet) -> Bool {
        originalValues == CompletedWorkoutEditSetValues(set: set)
    }

    fileprivate func mergingSavedChanges(from set: LoggedSet) throws -> Self {
        guard let original = originalValues else { return self }
        let saved = CompletedWorkoutEditSetValues(set: set)
        if isRemoved {
            guard saved == original else { throw WorkoutHistoryMutationError.editConflict }
            return self
        }
        var merged = self
        merged.weight = try mergedHistoryValue(
            original: original.weight, edited: weight, saved: saved.weight, areEqual: historyNumbersAreEqual
        )
        merged.reps = try mergedHistoryValue(original: original.reps, edited: reps, saved: saved.reps)
        merged.durationSeconds = try mergedHistoryValue(
            original: original.durationSeconds, edited: durationSeconds, saved: saved.durationSeconds
        )
        merged.rpe = try mergedHistoryValue(
            original: original.rpe, edited: rpe, saved: saved.rpe, areEqual: historyNumbersAreEqual
        )
        merged.kind = try mergedHistoryValue(original: original.kind, edited: kind, saved: saved.kind)
        if isCompleted != original.isCompleted,
           saved.isCompleted != isCompleted,
           saved.completedAt != original.completedAt {
            throw WorkoutHistoryMutationError.editConflict
        }
        merged.isCompleted = try mergedHistoryValue(original: original.isCompleted, edited: isCompleted, saved: saved.isCompleted)
        merged.notes = try mergedHistoryValue(original: original.notes, edited: notes, saved: saved.notes)
        return merged
    }
}

private struct CompletedWorkoutEditSetValues: Equatable {
    let weight: Double?
    let reps: Int?
    let durationSeconds: Int?
    let rpe: Double?
    let kind: SetKind
    let isCompleted: Bool
    let completedAt: Date?
    let notes: String

    init(set: LoggedSet) {
        weight = WorkoutNumericInputPolicy.validatedWeight(set.weight)
        reps = WorkoutNumericInputPolicy.validatedReps(set.reps)
        durationSeconds = WorkoutNumericInputPolicy.validatedDuration(set.durationSeconds)
        rpe = WorkoutNumericInputPolicy.validatedRPE(set.rpe)
        kind = set.kind
        isCompleted = set.isCompleted
        completedAt = set.completedAt
        notes = set.notes
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        historyNumbersAreEqual(lhs.weight, rhs.weight) && lhs.reps == rhs.reps &&
            lhs.durationSeconds == rhs.durationSeconds &&
            historyNumbersAreEqual(lhs.rpe, rhs.rpe) && lhs.kind == rhs.kind &&
            lhs.isCompleted == rhs.isCompleted && lhs.completedAt == rhs.completedAt && lhs.notes == rhs.notes
    }
}

private func mergedHistoryValue<Value: Equatable>(
    original: Value, edited: Value, saved: Value,
    areEqual: (Value, Value) -> Bool = (==)
) throws -> Value {
    guard !areEqual(edited, original) else { return saved }
    guard areEqual(saved, original) || areEqual(saved, edited) else { throw WorkoutHistoryMutationError.editConflict }
    return edited
}

private func historyNumbersAreEqual(_ lhs: Double?, _ rhs: Double?) -> Bool {
    switch (lhs, rhs) {
    case (.none, .none): true
    case let (.some(lhs), .some(rhs)): abs(lhs - rhs) < 0.0001
    default: false
    }
}

@MainActor
public struct WorkoutHistoryMutationService {
    public init() {}

    private let recorder = SyncOutboxRecorder()

    public func saveCompletedWorkoutEdit(
        _ draft: CompletedWorkoutEditDraft,
        for session: WorkoutSession,
        ownerTokenIdentifier: String? = nil,
        context: ModelContext,
        now: Date = .now
    ) throws {
        try validateEditable(session, ownerTokenIdentifier: ownerTokenIdentifier)
        try validateDraftReferences(draft, for: session, ownerTokenIdentifier: ownerTokenIdentifier)
        let draft = try draft.mergingSavedChanges(from: session)

        var didChange = false
        var didChangeSessionFields = false
        var didChangeChildRecords = false
        let shouldRecordOwnerlessOutbox = try shouldRecordOwnerlessOutbox(
            for: session,
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context
        )

        let normalizedDurationSeconds = max(0, draft.durationSeconds)
        let resolvedStartedAt = draft.didEditDate
            ? try draft.resolvedStartedAt(now: now)
            : session.startedAt
        let willChangeDate = resolvedStartedAt != session.startedAt
        let willChangeSessionFields = session.title != draft.title ||
            session.notes != draft.notes ||
            session.effectiveDurationSeconds() != normalizedDurationSeconds ||
            willChangeDate

        if willChangeSessionFields {
            try claimOwnerlessWorkoutGraphIfNeeded(
                session,
                ownerTokenIdentifier: ownerTokenIdentifier,
                context: context,
                now: now
            )
        }

        if session.title != draft.title {
            session.title = draft.title
            didChangeSessionFields = true
        }

        if session.notes != draft.notes {
            session.notes = draft.notes
            didChangeSessionFields = true
        }

        if willChangeDate || session.effectiveDurationSeconds() != normalizedDurationSeconds {
            session.startedAt = resolvedStartedAt
            session.durationSeconds = normalizedDurationSeconds
            session.endedAt = resolvedStartedAt.addingTimeInterval(TimeInterval(normalizedDurationSeconds))
            didChangeSessionFields = true
        }

        if didChangeSessionFields {
            session.stampEdit(now: now)
            try recordUpdateIfNeeded(
                entityKind: .workoutSession,
                entityID: session.id,
                ownerTokenIdentifier: ownerTokenIdentifier,
                shouldRecordOwnerlessOutbox: shouldRecordOwnerlessOutbox,
                context: context,
                now: now
            )
            didChange = true
        }

        if draft.hasStructureChange {
            try applyStructure(
                of: draft,
                to: session,
                ownerTokenIdentifier: ownerTokenIdentifier,
                shouldRecordOwnerlessOutbox: shouldRecordOwnerlessOutbox,
                context: context,
                now: now
            )
            didChange = true
            didChangeChildRecords = true
        }

        let visibleLoggedExercises = session.sortedLoggedExercises
        var loggedExercisesByID: [UUID: LoggedExercise] = [:]
        for loggedExercise in visibleLoggedExercises {
            loggedExercisesByID[loggedExercise.id] = loggedExercise
        }

        for exerciseDraft in draft.exercises {
            guard let loggedExercise = loggedExercisesByID[exerciseDraft.id] else {
                throw WorkoutHistoryMutationError.missingLoggedExercise
            }

            if loggedExercise.notes != exerciseDraft.notes {
                try claimOwnerlessWorkoutGraphIfNeeded(
                    session,
                    ownerTokenIdentifier: ownerTokenIdentifier,
                    context: context,
                    now: now
                )
                loggedExercise.notes = exerciseDraft.notes
                let previous = loggedExercise.updatedAt
                loggedExercise.stampEdit(now: now)
                try recordUpdateIfNeeded(
                    entityKind: .loggedExercise,
                    entityID: loggedExercise.id,
                    ownerTokenIdentifier: ownerTokenIdentifier,
                    shouldRecordOwnerlessOutbox: shouldRecordOwnerlessOutbox,
                    fieldScope: .content,
                    previousUpdatedAt: previous,
                    context: context,
                    now: now
                )
                didChange = true
                didChangeChildRecords = true
            }

            let visibleSets = loggedExercise.sortedSets
            var visibleSetsByID: [UUID: LoggedSet] = [:]
            for set in visibleSets {
                visibleSetsByID[set.id] = set
            }

            for rawSetDraft in exerciseDraft.sets {
                let setDraft = normalizedNumericValues(in: rawSetDraft)
                guard let savedID = setDraft.savedID else { continue }
                guard let set = visibleSetsByID[savedID] else {
                    throw WorkoutHistoryMutationError.missingLoggedSet
                }

                if setDraft.isRemoved {
                    try claimOwnerlessWorkoutGraphIfNeeded(
                        session,
                        ownerTokenIdentifier: ownerTokenIdentifier,
                        context: context,
                        now: now
                    )
                    set.markDeleted(now: now)
                    try recordDeleteIfNeeded(
                        entityKind: .loggedSet,
                        entityID: set.id,
                        ownerTokenIdentifier: ownerTokenIdentifier,
                        shouldRecordOwnerlessOutbox: shouldRecordOwnerlessOutbox,
                        context: context,
                        now: now
                    )
                    didChange = true
                    didChangeChildRecords = true
                } else if hasChanges(setDraft, for: set) {
                    try claimOwnerlessWorkoutGraphIfNeeded(
                        session,
                        ownerTokenIdentifier: ownerTokenIdentifier,
                        context: context,
                        now: now
                    )
                    _ = apply(setDraft, to: set, now: now)
                    try recordUpdateIfNeeded(
                        entityKind: .loggedSet,
                        entityID: set.id,
                        ownerTokenIdentifier: ownerTokenIdentifier,
                        shouldRecordOwnerlessOutbox: shouldRecordOwnerlessOutbox,
                        context: context,
                        now: now
                    )
                    didChange = true
                    didChangeChildRecords = true
                }
            }

            if setsNeedReindex(for: loggedExercise) {
                try claimOwnerlessWorkoutGraphIfNeeded(
                    session,
                    ownerTokenIdentifier: ownerTokenIdentifier,
                    context: context,
                    now: now
                )
                _ = try reindexVisibleSets(
                    for: loggedExercise,
                    ownerTokenIdentifier: ownerTokenIdentifier,
                    shouldRecordOwnerlessOutbox: shouldRecordOwnerlessOutbox,
                    context: context,
                    now: now
                )
                didChange = true
                didChangeChildRecords = true
            }

            let newSetDrafts = exerciseDraft.sets
                .map(normalizedNumericValues(in:))
                .filter { $0.isNew && !$0.isRemoved && !isEmptyNewSet($0) }
            for setDraft in newSetDrafts {
                try claimOwnerlessWorkoutGraphIfNeeded(
                    session,
                    ownerTokenIdentifier: ownerTokenIdentifier,
                    context: context,
                    now: now
                )
                let nextOrderIndex = (loggedExercise.sortedSets.map(\.orderIndex).max() ?? -1) + 1
                let set = LoggedSet(
                    orderIndex: nextOrderIndex,
                    weight: setDraft.weight,
                    reps: setDraft.reps,
                    durationSeconds: setDraft.durationSeconds,
                    rpe: setDraft.rpe,
                    kind: setDraft.kind,
                    isCompleted: setDraft.isCompleted,
                    completedAt: setDraft.isCompleted ? (setDraft.completedAt ?? now) : nil,
                    notes: setDraft.notes,
                    createdAt: now,
                    updatedAt: now
                )
                set.loggedExercise = loggedExercise
                context.insert(set)
                loggedExercise.sets.append(set)
                try recordCreateIfNeeded(
                    entityKind: .loggedSet,
                    entityID: set.id,
                    ownerTokenIdentifier: ownerTokenIdentifier,
                    shouldRecordOwnerlessOutbox: shouldRecordOwnerlessOutbox,
                    context: context,
                    now: now
                )
                didChange = true
                didChangeChildRecords = true
            }
        }

        if didChangeChildRecords && !didChangeSessionFields {
            session.stampEdit(now: now)
            try recordUpdateIfNeeded(
                entityKind: .workoutSession,
                entityID: session.id,
                ownerTokenIdentifier: ownerTokenIdentifier,
                shouldRecordOwnerlessOutbox: shouldRecordOwnerlessOutbox,
                context: context,
                now: now
            )
        }

        guard didChange else { return }
        try context.save()
    }

    public func deleteWorkoutHistory(
        _ session: WorkoutSession,
        ownerTokenIdentifier: String? = nil,
        context: ModelContext,
        now: Date = .now
    ) throws {
        try validateEditable(session, ownerTokenIdentifier: ownerTokenIdentifier)

        session.syncOwnerTokenIdentifier = ownerTokenIdentifier ?? session.syncOwnerTokenIdentifier
        session.markDeletedCascade(now: now)
        try recorder.recordDelete(
            entityKind: .workoutSession,
            entityID: session.id,
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context,
            now: now
        )

        for loggedExercise in session.loggedExercises {
            try recorder.recordDelete(
                entityKind: .loggedExercise,
                entityID: loggedExercise.id,
                ownerTokenIdentifier: ownerTokenIdentifier,
                context: context,
                now: now
            )

            for set in loggedExercise.sets {
                try recorder.recordDelete(
                    entityKind: .loggedSet,
                    entityID: set.id,
                    ownerTokenIdentifier: ownerTokenIdentifier,
                    context: context,
                    now: now
                )
            }
        }

        try context.save()
    }

    private func validateEditable(_ session: WorkoutSession, ownerTokenIdentifier: String?) throws {
        guard session.status == .completed, !session.isDeleted else {
            throw WorkoutHistoryMutationError.cannotEditWorkout
        }

        guard session.allowsHistoryMutation(ownerTokenIdentifier: ownerTokenIdentifier) else {
            throw WorkoutHistoryMutationError.ownerMismatch
        }
    }

    private func validateDraftReferences(
        _ draft: CompletedWorkoutEditDraft,
        for session: WorkoutSession,
        ownerTokenIdentifier: String?
    ) throws {
        let exercisesByID = Dictionary(uniqueKeysWithValues: session.sortedLoggedExercises.map { ($0.id, $0) })
        for exerciseDraft in draft.exercises {
            if let added = exerciseDraft.addedExercise {
                guard !added.isArchived, !added.isDeleted, added.isVisible(to: ownerTokenIdentifier) else {
                    throw WorkoutHistoryMutationError.unavailableExercise
                }
                continue
            }
            guard let loggedExercise = exercisesByID[exerciseDraft.id] else {
                throw WorkoutHistoryMutationError.missingLoggedExercise
            }
            let setsByID = Dictionary(uniqueKeysWithValues: loggedExercise.sortedSets.map { ($0.id, $0) })
            for savedID in exerciseDraft.sets.compactMap(\.savedID) where setsByID[savedID] == nil {
                throw WorkoutHistoryMutationError.missingLoggedSet
            }
        }
    }

    /// Removes, inserts, orders, and groups exercises to match the draft. Added
    /// exercises arrive without sets; the set pass that follows inserts them.
    private func applyStructure(
        of draft: CompletedWorkoutEditDraft,
        to session: WorkoutSession,
        ownerTokenIdentifier: String?,
        shouldRecordOwnerlessOutbox: Bool,
        context: ModelContext,
        now: Date
    ) throws {
        // Claim before inserting, so the claim's graph doesn't include additions.
        try claimOwnerlessWorkoutGraphIfNeeded(
            session,
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context,
            now: now
        )

        let keptIDs = Set(draft.exercises.map(\.id))
        for removed in session.sortedLoggedExercises where !keptIDs.contains(removed.id) {
            let sets = removed.sortedSets
            removed.markDeleted(now: now)
            try recordDeleteIfNeeded(
                entityKind: .loggedExercise,
                entityID: removed.id,
                ownerTokenIdentifier: ownerTokenIdentifier,
                shouldRecordOwnerlessOutbox: shouldRecordOwnerlessOutbox,
                context: context,
                now: now
            )
            for set in sets {
                set.markDeleted(now: now)
                try recordDeleteIfNeeded(
                    entityKind: .loggedSet,
                    entityID: set.id,
                    ownerTokenIdentifier: ownerTokenIdentifier,
                    shouldRecordOwnerlessOutbox: shouldRecordOwnerlessOutbox,
                    context: context,
                    now: now
                )
            }
        }

        var loggedExercisesByID = Dictionary(uniqueKeysWithValues: session.sortedLoggedExercises.map { ($0.id, $0) })
        var insertedIDs: Set<UUID> = []
        for exerciseDraft in draft.exercises {
            guard let added = exerciseDraft.addedExercise else { continue }
            let loggedExercise = LoggedExercise(
                id: exerciseDraft.id,
                orderIndex: 0,
                exercise: added,
                trackingMethod: exerciseDraft.trackingMethod,
                notes: exerciseDraft.notes,
                createdAt: now,
                updatedAt: now
            )
            loggedExercise.session = session
            context.insert(loggedExercise)
            session.loggedExercises.append(loggedExercise)
            loggedExercisesByID[loggedExercise.id] = loggedExercise
            insertedIDs.insert(loggedExercise.id)
            try recordCreateIfNeeded(
                entityKind: .loggedExercise,
                entityID: loggedExercise.id,
                ownerTokenIdentifier: ownerTokenIdentifier,
                shouldRecordOwnerlessOutbox: shouldRecordOwnerlessOutbox,
                context: context,
                now: now
            )
        }

        let groupIDs = SupersetGrouping.normalized(draft.exercises.map(\.supersetGroupID))
        for (index, exerciseDraft) in draft.exercises.enumerated() {
            guard let loggedExercise = loggedExercisesByID[exerciseDraft.id] else {
                throw WorkoutHistoryMutationError.missingLoggedExercise
            }
            var didChange = false
            if loggedExercise.orderIndex != index {
                loggedExercise.orderIndex = index
                didChange = true
            }
            if loggedExercise.supersetGroupID != groupIDs[index] {
                loggedExercise.supersetGroupID = groupIDs[index]
                loggedExercise.hasLocalSupersetChange = true
                didChange = true
            }
            guard didChange, !insertedIDs.contains(loggedExercise.id) else { continue }
            let previous = loggedExercise.updatedAt
            loggedExercise.stampEdit(now: now)
            try recordUpdateIfNeeded(
                entityKind: .loggedExercise,
                entityID: loggedExercise.id,
                ownerTokenIdentifier: ownerTokenIdentifier,
                shouldRecordOwnerlessOutbox: shouldRecordOwnerlessOutbox,
                fieldScope: .layout,
                previousUpdatedAt: previous,
                context: context,
                now: now
            )
        }
    }

    private func claimOwnerlessWorkoutGraphIfNeeded(
        _ session: WorkoutSession,
        ownerTokenIdentifier: String?,
        context: ModelContext,
        now: Date
    ) throws {
        guard let ownerTokenIdentifier, session.syncOwnerTokenIdentifier == nil else { return }
        guard try OwnerlessWorkoutGraphBootstrapPolicy.canBootstrap(
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context
        ) else {
            throw WorkoutHistoryMutationError.ownerlessBootstrapBlocked
        }

        session.syncOwnerTokenIdentifier = ownerTokenIdentifier
        try recorder.recordCreate(
            entityKind: .workoutSession,
            entityID: session.id,
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context,
            now: now
        )
        for loggedExercise in session.sortedLoggedExercises where !loggedExercise.isDeleted {
            try recorder.recordCreate(
                entityKind: .loggedExercise,
                entityID: loggedExercise.id,
                ownerTokenIdentifier: ownerTokenIdentifier,
                context: context,
                now: now
            )
            for set in loggedExercise.sortedSets where !set.isDeleted {
                try recorder.recordCreate(
                    entityKind: .loggedSet,
                    entityID: set.id,
                    ownerTokenIdentifier: ownerTokenIdentifier,
                    context: context,
                    now: now
                )
            }
        }
    }

    private func hasChanges(_ draft: CompletedWorkoutEditSetDraft, for set: LoggedSet) -> Bool {
        !Self.weightsAreEqual(set.weight, draft.weight) ||
            set.reps != draft.reps ||
            set.durationSeconds != draft.durationSeconds ||
            !Self.weightsAreEqual(set.rpe, draft.rpe) ||
            set.kind != draft.kind ||
            set.isCompleted != draft.isCompleted ||
            set.notes != draft.notes
    }

    private func apply(_ draft: CompletedWorkoutEditSetDraft, to set: LoggedSet, now: Date) -> Bool {
        var didChange = false

        if !Self.weightsAreEqual(set.weight, draft.weight) {
            set.weight = draft.weight
            didChange = true
        }

        if set.reps != draft.reps {
            set.reps = draft.reps
            didChange = true
        }

        if set.durationSeconds != draft.durationSeconds {
            set.durationSeconds = draft.durationSeconds
            set.knowsDuration = true
            didChange = true
        }

        if !Self.weightsAreEqual(set.rpe, draft.rpe) {
            set.rpe = draft.rpe
            didChange = true
        }

        if set.kind != draft.kind {
            set.kindRaw = draft.kind.rawValue
            didChange = true
        }

        if set.isCompleted != draft.isCompleted {
            set.isCompleted = draft.isCompleted
            set.completedAt = draft.isCompleted ? now : nil
            didChange = true
        }

        if set.notes != draft.notes {
            set.notes = draft.notes
            didChange = true
        }

        guard didChange else { return false }
        set.stampEdit(now: now)
        return true
    }

    private func setsNeedReindex(for loggedExercise: LoggedExercise) -> Bool {
        loggedExercise.sortedSets.enumerated().contains { index, set in
            set.orderIndex != index
        }
    }

    private func reindexVisibleSets(
        for loggedExercise: LoggedExercise,
        ownerTokenIdentifier: String?,
        shouldRecordOwnerlessOutbox: Bool,
        context: ModelContext,
        now: Date
    ) throws -> Bool {
        var didChange = false
        for (index, set) in loggedExercise.sortedSets.enumerated() where set.orderIndex != index {
            set.orderIndex = index
            set.stampEdit(now: now)
            try recordUpdateIfNeeded(
                entityKind: .loggedSet,
                entityID: set.id,
                ownerTokenIdentifier: ownerTokenIdentifier,
                shouldRecordOwnerlessOutbox: shouldRecordOwnerlessOutbox,
                context: context,
                now: now
            )
            didChange = true
        }
        return didChange
    }

    private func shouldRecordOwnerlessOutbox(
        for session: WorkoutSession,
        ownerTokenIdentifier: String?,
        context: ModelContext
    ) throws -> Bool {
        guard ownerTokenIdentifier == nil, session.syncOwnerTokenIdentifier == nil else {
            return false
        }

        return try hasActiveOwnerlessOutboxEntry(
            entityKind: .workoutSession,
            entityID: session.id,
            context: context
        )
    }

    private func hasActiveOwnerlessOutboxEntry(
        entityKind: SyncEntityKind,
        entityID: UUID,
        context: ModelContext
    ) throws -> Bool {
        let entityKindRaw = entityKind.rawValue
        let completedStatus = SyncOutboxStatus.completed.rawValue
        return try context.fetch(FetchDescriptor<SyncOutboxEntry>(
            predicate: #Predicate { entry in
                entry.entityKindRaw == entityKindRaw
                    && entry.entityID == entityID
                    && entry.ownerTokenIdentifier == nil
                    && entry.statusRaw != completedStatus
                    && entry.operationRaw != ""
            }
        ))
        .contains { $0.isActive && $0.operation != nil }
    }

    private func recordCreateIfNeeded(
        entityKind: SyncEntityKind,
        entityID: UUID,
        ownerTokenIdentifier: String?,
        shouldRecordOwnerlessOutbox: Bool,
        context: ModelContext,
        now: Date
    ) throws {
        guard ownerTokenIdentifier != nil || shouldRecordOwnerlessOutbox else { return }
        try recorder.recordCreate(
            entityKind: entityKind,
            entityID: entityID,
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context,
            now: now
        )
    }

    private func recordUpdateIfNeeded(
        entityKind: SyncEntityKind,
        entityID: UUID,
        ownerTokenIdentifier: String?,
        shouldRecordOwnerlessOutbox: Bool,
        fieldScope: SyncFieldScope? = nil,
        previousUpdatedAt: Date? = nil,
        context: ModelContext,
        now: Date
    ) throws {
        guard ownerTokenIdentifier != nil || shouldRecordOwnerlessOutbox else { return }
        try recorder.recordUpdate(
            entityKind: entityKind,
            entityID: entityID,
            ownerTokenIdentifier: ownerTokenIdentifier,
            fieldScope: fieldScope,
            previousUpdatedAt: previousUpdatedAt,
            context: context,
            now: now
        )
    }

    private func recordDeleteIfNeeded(
        entityKind: SyncEntityKind,
        entityID: UUID,
        ownerTokenIdentifier: String?,
        shouldRecordOwnerlessOutbox: Bool,
        context: ModelContext,
        now: Date
    ) throws {
        guard ownerTokenIdentifier != nil || shouldRecordOwnerlessOutbox else { return }
        try recorder.recordDelete(
            entityKind: entityKind,
            entityID: entityID,
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context,
            now: now
        )
    }

    /// A blank row isn't saved, whatever its kind. An added exercise's rows
    /// carry the kinds of its last performance before anything is entered.
    private func isEmptyNewSet(_ draft: CompletedWorkoutEditSetDraft) -> Bool {
        draft.weight == nil &&
            draft.reps == nil &&
            draft.durationSeconds == nil &&
            draft.rpe == nil &&
            !draft.isCompleted &&
            draft.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func normalizedNumericValues(
        in draft: CompletedWorkoutEditSetDraft
    ) -> CompletedWorkoutEditSetDraft {
        var normalized = draft
        normalized.weight = WorkoutNumericInputPolicy.validatedWeight(draft.weight)
        normalized.reps = WorkoutNumericInputPolicy.validatedReps(draft.reps)
        normalized.durationSeconds = WorkoutNumericInputPolicy.validatedDuration(draft.durationSeconds)
        normalized.rpe = WorkoutNumericInputPolicy.validatedRPE(draft.rpe)
        return normalized
    }

    private static func weightsAreEqual(_ lhs: Double?, _ rhs: Double?) -> Bool {
        historyNumbersAreEqual(lhs, rhs)
    }
}
