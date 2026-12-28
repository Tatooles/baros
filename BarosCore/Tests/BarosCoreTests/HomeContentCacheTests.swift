import SwiftData
import XCTest
@testable import BarosCore

@MainActor
final class HomeContentCacheTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    func testReusesTheResultUntilSomethingItDependsOnChanges() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let context = container.mainContext
        let first = workout("First", daysAgo: 3), second = workout("Second", daysAgo: 2), third = workout("Third", daysAgo: 1)
        for session in [first, second, third] { context.insert(session) }
        let cache = HomeContentCache()
        var derivations = 0
        func titles(_ sessions: [WorkoutSession], owner: String? = nil, changes: Int = 0, at date: Date? = nil) -> [String] {
            let now = date ?? self.now
            return cache.value(sessions: sessions, ownerTokenIdentifier: owner, savedHistoryChangeCount: changes, now: now) {
                derivations += 1
                return RingWorkout.ringWorkouts(from: $0.completedSessions, now: now)
            }.ringWorkouts.map(\.title)
        }

        XCTAssertEqual(titles([second, first]), ["Second", "First"])
        XCTAssertEqual(titles([second, first]), ["Second", "First"])
        XCTAssertEqual(derivations, 1, "A redraw with nothing new must not derive again")

        // One workout deleted and another added in the same save: the count stays the same.
        XCTAssertEqual(titles([third, first]), ["Third", "First"])

        first.title = "Renamed"
        XCTAssertEqual(titles([third, first], changes: 1), ["Third", "Renamed"])

        third.syncOwnerTokenIdentifier = "issuer|a"
        XCTAssertEqual(titles([third, first], owner: "issuer|b", changes: 1), ["Renamed"])

        derivations = 0
        _ = titles([third, first], owner: "issuer|b", changes: 1, at: now.addingTimeInterval(86_400))
        XCTAssertEqual(derivations, 1, "A new day must derive again")
    }

    func testAddsAWorkoutOnceItsEndTimePasses() throws {
        let container = try SwiftDataTestSupport.makeInMemoryContainer()
        let ending = workout("Ending", daysAgo: 0)
        container.mainContext.insert(ending)
        let end = try XCTUnwrap(ending.endedAt)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let cache = HomeContentCache()
        func titles(at now: Date) -> [String] {
            cache.value(sessions: [ending], ownerTokenIdentifier: nil, savedHistoryChangeCount: 0, now: now, calendar: utc) {
                RingWorkout.ringWorkouts(from: $0.completedSessions, now: now)
            }.ringWorkouts.map(\.title)
        }

        // All on one day, so only the end time can change the answer.
        XCTAssertEqual(titles(at: now), [])
        XCTAssertEqual(titles(at: end.addingTimeInterval(-1)), [])
        XCTAssertEqual(titles(at: end), ["Ending"])
    }

    private func workout(_ title: String, daysAgo: Double) -> WorkoutSession {
        let start = now.addingTimeInterval(-86_400 * daysAgo)
        return WorkoutSession(title: title, startedAt: start, endedAt: start.addingTimeInterval(3600),
                              durationSeconds: 3600, status: .completed, source: .blank)
    }
}
