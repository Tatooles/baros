import SwiftData
import SwiftUI
import XCTest
@testable import Baros
@testable import BarosCore

/// The open workout screen follows its own row in the store.
@MainActor
final class WorkoutHistoryDestinationViewTests: XCTestCase {
    private var window: UIWindow!

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
    }

    func testOpenWorkoutShowsSavedEditsThenBecomesUnavailableWhenTombstoned() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let session = insertWorkout("Push Day", into: context)
        insertWorkout("Leg Day", into: context)
        try context.save()
        try show(session.id, in: container)
        await waitForText("Push Day")

        session.title = "Pull Day"
        session.touch()
        try context.save()
        await waitForText("Pull Day")

        // A sync pull tombstones the row on the main context.
        session.markDeletedCascade()
        try context.save()
        await waitForText("Workout Unavailable")
        XCTAssertFalse(texts.contains { $0.contains("Pull Day") })
    }

    func testOpenWorkoutBecomesUnavailableWhenAnotherContextRemovesItsRow() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let session = insertWorkout("Push Day", into: container.mainContext)
        insertWorkout("Leg Day", into: container.mainContext)
        try container.mainContext.save()
        let id = session.id
        try show(id, in: container)
        await waitForText("Push Day")

        // Local-data reset deletes rows through its own context.
        let other = ModelContext(container)
        for row in try other.fetch(FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.id == id })) {
            other.delete(row)
        }
        try other.save()
        await waitForText("Workout Unavailable")
    }

    private func show(_ sessionID: UUID, in container: ModelContainer) throws {
        let scheduler = SyncScheduler()
        let owner = CurrentOwnerCoordinator(
            authenticationClient: PendingCurrentOwnerUITestAuthenticationClient(),
            syncScheduler: scheduler,
            clerkSessionProvider: SignedOutSessionProvider(),
            startupMode: .signedOut
        )
        let root = NavigationStack { WorkoutHistoryDestinationView(sessionID: sessionID) }
            .environment(owner)
            .environment(scheduler)
            .modelContainer(container)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
    }

    private func waitForText(_ text: String, file: StaticString = #filePath, line: UInt = #line) async {
        let appears = XCTNSPredicateExpectation(
            predicate: NSPredicate { [weak self] _, _ in
                MainActor.assumeIsolated { self?.texts.contains { $0.contains(text) } ?? false }
            },
            object: nil
        )
        let result = await XCTWaiter().fulfillment(of: [appears], timeout: 10)
        XCTAssertEqual(result, .completed, "\(text) not in \(texts)", file: file, line: line)
    }

    /// Accessibility labels in the window, as VoiceOver would read them.
    private var texts: [String] {
        var found: [String] = []
        func visit(_ object: NSObject) {
            if let label = object.accessibilityLabel { found.append(label) }
            let elements = object.accessibilityElements as? [NSObject]
                ?? (0..<max(0, object.accessibilityElementCount() == NSNotFound ? 0 : object.accessibilityElementCount()))
                .compactMap { object.accessibilityElement(at: $0) as? NSObject }
            elements.forEach(visit)
            (object as? UIView)?.subviews.forEach(visit)
        }
        if let window { visit(window) }
        return found
    }

    @discardableResult
    private func insertWorkout(_ title: String, into context: ModelContext) -> WorkoutSession {
        let session = WorkoutSession(
            title: title, startedAt: .now, durationSeconds: 600, status: .completed, source: .blank
        )
        context.insert(session)
        return session
    }
}

@MainActor
private final class SignedOutSessionProvider: CurrentOwnerClerkSessionProviding {
    let state = CurrentOwnerClerkSessionState(hasActiveSession: false)
    func waitUntilLoaded() async {}
    func observeSessionStates(_ receive: @MainActor @escaping (CurrentOwnerClerkSessionState) -> Void) async {}
}
