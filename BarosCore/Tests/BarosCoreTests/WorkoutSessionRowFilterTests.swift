import SwiftData
import XCTest
@testable import BarosCore

@MainActor
final class WorkoutSessionRowFilterTests: XCTestCase {
    /// Predicates compare raw strings, so a renamed status would silently hide workouts.
    func testRowFiltersReturnEveryWorkoutWithTheirStatusOfAnyOwner() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        for status in [WorkoutSessionStatus.active, .completed, .discarded] {
            for owner in [nil, "issuer|other"] {
                context.insert(WorkoutSession(title: "\(status.rawValue) \(owner ?? "none")", startedAt: .now,
                                              status: status, source: .blank, syncOwnerTokenIdentifier: owner))
            }
        }
        try context.save()

        let active = try context.fetch(FetchDescriptor(predicate: WorkoutSession.activeRows))
        let completed = try context.fetch(FetchDescriptor(predicate: WorkoutSession.completedRows))

        XCTAssertEqual(Set(active.map(\.title)), ["active none", "active issuer|other"])
        XCTAssertEqual(Set(completed.map(\.title)), ["completed none", "completed issuer|other"])
    }
}
