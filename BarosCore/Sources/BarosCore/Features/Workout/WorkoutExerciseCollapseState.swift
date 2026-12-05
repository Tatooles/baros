import Foundation

public struct WorkoutExerciseCollapseItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    let supersetGroupID: UUID?
    let isComplete: Bool

    init(id: UUID, supersetGroupID: UUID? = nil, isComplete: Bool) {
        self.id = id
        self.supersetGroupID = supersetGroupID
        self.isComplete = isComplete
    }

    public init(_ loggedExercise: LoggedExercise) {
        var hasActiveSet = false
        var allCompleted = true
        for set in loggedExercise.sets where set.deletedAt == nil {
            hasActiveSet = true
            if !set.isCompleted {
                allCompleted = false
                break
            }
        }
        self.init(
            id: loggedExercise.id,
            supersetGroupID: loggedExercise.supersetGroupID,
            isComplete: hasActiveSet && allCompleted
        )
    }
}

public struct WorkoutExerciseCollapseState: Equatable, Sendable {
    private(set) var collapsedExerciseIDs: Set<UUID>
    private var manuallyExpandedCompleteExerciseIDs: Set<UUID>

    public init() {
        self.collapsedExerciseIDs = []
        self.manuallyExpandedCompleteExerciseIDs = []
    }

    init(collapsedExerciseIDs: Set<UUID>) {
        self.collapsedExerciseIDs = collapsedExerciseIDs
        self.manuallyExpandedCompleteExerciseIDs = []
    }

    public func isCollapsed(_ exerciseID: UUID) -> Bool {
        collapsedExerciseIDs.contains(exerciseID)
    }

    public mutating func reconcile(with exercises: [WorkoutExerciseCollapseItem]) {
        let validIDs = Set(exercises.map(\.id))
        let completeIDs = Set(exercises.lazy.filter(\.isComplete).map(\.id))
        collapsedExerciseIDs.formIntersection(validIDs)
        manuallyExpandedCompleteExerciseIDs.formIntersection(completeIDs)
    }

    @discardableResult
    public mutating func setManualCollapsed(
        _ isCollapsed: Bool,
        for exerciseID: UUID,
        exercises: [WorkoutExerciseCollapseItem]
    ) -> Set<UUID> {
        reconcile(with: exercises)
        if isCollapsed {
            collapsedExerciseIDs.insert(exerciseID)
            manuallyExpandedCompleteExerciseIDs.remove(exerciseID)
            return []
        }

        collapsedExerciseIDs.remove(exerciseID)
        if exercises.first(where: { $0.id == exerciseID })?.isComplete == true {
            manuallyExpandedCompleteExerciseIDs.insert(exerciseID)
        } else {
            manuallyExpandedCompleteExerciseIDs.remove(exerciseID)
        }
        return autoCollapseOtherCompletedBlocks(interactedExerciseID: exerciseID, exercises: exercises)
    }

    @discardableResult
    public mutating func handleInteraction(
        with exerciseID: UUID,
        exercises: [WorkoutExerciseCollapseItem]
    ) -> Set<UUID> {
        reconcile(with: exercises)
        return autoCollapseOtherCompletedBlocks(interactedExerciseID: exerciseID, exercises: exercises)
    }

    public static func containsCollapsedExerciseAbove(
        _ exerciseID: UUID,
        in newlyCollapsed: Set<UUID>,
        exercises: [WorkoutExerciseCollapseItem]
    ) -> Bool {
        guard !newlyCollapsed.isEmpty,
              let targetIndex = exercises.firstIndex(where: { $0.id == exerciseID }) else {
            return false
        }
        return exercises[..<targetIndex].contains { newlyCollapsed.contains($0.id) }
    }

    private mutating func autoCollapseOtherCompletedBlocks(
        interactedExerciseID: UUID,
        exercises: [WorkoutExerciseCollapseItem]
    ) -> Set<UUID> {
        let blocks = SupersetGrouping.blocks(exercises, groupID: \.supersetGroupID)
        guard let activeBlockIndex = blocks.firstIndex(where: { block in
            block.members.contains { $0.id == interactedExerciseID }
        }) else {
            return []
        }

        var newlyCollapsed: Set<UUID> = []
        for (index, block) in blocks.enumerated() where index != activeBlockIndex {
            guard block.members.allSatisfy(\.isComplete) else { continue }
            for member in block.members {
                guard !manuallyExpandedCompleteExerciseIDs.contains(member.id),
                      collapsedExerciseIDs.insert(member.id).inserted else {
                    continue
                }
                newlyCollapsed.insert(member.id)
            }
        }
        return newlyCollapsed
    }
}
