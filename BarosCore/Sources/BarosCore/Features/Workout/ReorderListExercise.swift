import Foundation

public protocol ReorderListExercise: Identifiable where ID == UUID {
    var name: String { get }
    var metadata: String? { get }
    var supersetGroupID: UUID? { get }
    var trailingDetail: String? { get }
    var isNew: Bool { get }
    var accessibilityValue: String { get }
}
