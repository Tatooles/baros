import SwiftData
import XCTest
@testable import BarosCore

@MainActor
final class AppleHealthSaveTriggerTests: XCTestCase {
    func testTriggersOnWorkoutInsertsEditsAndDeletesButNotBookkeeping() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        context.autosaveEnabled = false
        let old = WorkoutSession(title: "Old", startedAt: .distantPast, status: .completed, source: .blank)
        let log = SaveLog()
        let observer = NotificationCenter.default.addObserver(
            forName: ModelContext.didSave, object: context, queue: nil
        ) { log.triggers.append(PreviousSetsCacheSaveChanges(notification: $0).touchesWorkouts) }
        defer { NotificationCenter.default.removeObserver(observer) }

        context.insert(old)
        try context.save()
        old.deletedAt = .now
        try context.save()
        context.insert(SyncCursorState(ownerTokenIdentifier: "owner"))
        try context.save()
        context.delete(old)
        try context.save()

        XCTAssertEqual(log.triggers, [true, true, false, true], "Insert, tombstone, sync bookkeeping, delete")
    }
}

/// `didSave` posts synchronously inside `save()`, so only the test's own thread touches this.
private final class SaveLog: @unchecked Sendable {
    var triggers: [Bool] = []
}
