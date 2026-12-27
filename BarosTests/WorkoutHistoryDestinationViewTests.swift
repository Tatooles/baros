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

    func testOpenWorkoutStaysThroughASavedEditThenBecomesUnavailableWhenTombstoned() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let session = insertWorkout("Push Day", into: context)
        insertWorkout("Leg Day", into: context)
        try context.save()
        try show(session.id, in: container)
        await waitForWorkout(isOpen: true)

        session.title = "Pull Day"
        session.touch()
        try context.save()
        window.layoutIfNeeded()
        XCTAssertTrue(isWorkoutOpen)

        // A sync pull tombstones the row on the main context.
        session.markDeletedCascade()
        try context.save()
        await waitForWorkout(isOpen: false)
    }

    func testOpenWorkoutBecomesUnavailableWhenAnotherContextRemovesItsRow() async throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let session = insertWorkout("Push Day", into: container.mainContext)
        insertWorkout("Leg Day", into: container.mainContext)
        try container.mainContext.save()
        let id = session.id
        try show(id, in: container)
        await waitForWorkout(isOpen: true)

        // Local-data reset deletes rows through its own context.
        let other = ModelContext(container)
        for row in try other.fetch(FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.id == id })) {
            other.delete(row)
        }
        try other.save()
        await waitForWorkout(isOpen: false)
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

    private func waitForWorkout(isOpen: Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let changes = XCTNSPredicateExpectation(
            predicate: NSPredicate { [weak self] _, _ in
                MainActor.assumeIsolated { self?.isWorkoutOpen == isOpen }
            },
            object: nil
        )
        let result = await XCTWaiter().fulfillment(of: [changes], timeout: 10)
        XCTAssertEqual(result, .completed, "Workout open: \(isWorkoutOpen)", file: file, line: line)
    }

    /// Only an open workout puts Edit and its actions menu in the navigation bar.
    /// The screen's text can't be read here: SwiftUI builds accessibility
    /// elements only when an assistive technology is on, and in CI none is.
    private var isWorkoutOpen: Bool {
        func navigationController(in controller: UIViewController) -> UINavigationController? {
            controller as? UINavigationController
                ?? controller.children.lazy.compactMap(navigationController(in:)).first
        }
        guard let root = window?.rootViewController,
              let item = navigationController(in: root)?.topViewController?.navigationItem else { return false }
        return !item.trailingItemGroups.flatMap(\.barButtonItems).isEmpty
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
