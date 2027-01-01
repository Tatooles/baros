import XCTest
@testable import BarosCore

@MainActor
final class NetworkPathObserverTests: XCTestCase {
    func testPathUpdatesPublishCoarseAvailabilityChanges() {
        let monitor = TestNetworkPathMonitor()
        let observer = NetworkPathObserver(
            monitor: monitor,
            makeRecoveryCandidate: { true }
        )
        var receivedAvailability: [NetworkAvailability] = []

        observer.start(
            onAvailabilityChange: { availability in
                receivedAvailability.append(availability)
            },
            onNetworkRecovery: { _ in }
        )
        monitor.send(.unavailable)
        monitor.send(.requiresConnection)
        monitor.send(.available)

        XCTAssertEqual(receivedAvailability, [.unavailable, .requiresConnection, .available])
    }

    func testInitialSatisfiedPathEstablishesBaselineWithoutRecovery() async throws {
        let monitor = TestNetworkPathMonitor()
        let observer = NetworkPathObserver(
            monitor: monitor,
            settlingDelay: .milliseconds(100),
            makeRecoveryCandidate: { true }
        )
        var recoveryCount = 0

        observer.start { _ in
            recoveryCount += 1
        }
        monitor.send(.available)
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertEqual(recoveryCount, 0)
    }

    func testRegainingAConnectionEmitsRecoveryAfterSettling() async throws {
        let monitor = TestNetworkPathMonitor()
        let observer = NetworkPathObserver(
            monitor: monitor,
            settlingDelay: .milliseconds(100),
            makeRecoveryCandidate: { true }
        )
        var recoveryCount = 0

        observer.start { _ in
            recoveryCount += 1
        }
        monitor.send(.unavailable)
        monitor.send(.available)
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertEqual(recoveryCount, 1)

        monitor.send(.requiresConnection)
        monitor.send(.available)
        try await Task.sleep(for: .milliseconds(300)) // allow-sleep: the settling delay runs on the real clock

        XCTAssertEqual(recoveryCount, 2)
    }

    func testFlappingPathCoalescesToOneSettledRecovery() async throws {
        let monitor = TestNetworkPathMonitor()
        let observer = NetworkPathObserver(
            monitor: monitor,
            settlingDelay: .milliseconds(200),
            makeRecoveryCandidate: { true }
        )
        var recoveryCount = 0

        observer.start { _ in
            recoveryCount += 1
        }
        monitor.send(.unavailable)
        monitor.send(.available)
        try await Task.sleep(for: .milliseconds(5))
        monitor.send(.unavailable)
        monitor.send(.available)
        try await Task.sleep(for: .milliseconds(400))

        XCTAssertEqual(recoveryCount, 1)
    }

    func testPathDropDuringSettlingCancelsRecovery() async throws {
        let monitor = TestNetworkPathMonitor()
        let observer = NetworkPathObserver(
            monitor: monitor,
            settlingDelay: .milliseconds(200),
            makeRecoveryCandidate: { true }
        )
        var recoveryCount = 0

        observer.start { _ in
            recoveryCount += 1
        }
        monitor.send(.unavailable)
        monitor.send(.available)
        try await Task.sleep(for: .milliseconds(5))
        monitor.send(.unavailable)
        try await Task.sleep(for: .milliseconds(400))

        XCTAssertEqual(recoveryCount, 0)
    }

    func testRepeatedIdenticalStatusesDoNotDuplicateRecovery() async throws {
        let monitor = TestNetworkPathMonitor()
        let observer = NetworkPathObserver(
            monitor: monitor,
            settlingDelay: .milliseconds(100),
            makeRecoveryCandidate: { true }
        )
        var recoveryCount = 0

        observer.start { _ in
            recoveryCount += 1
        }
        monitor.send(.unavailable)
        monitor.send(.unavailable)
        monitor.send(.available)
        monitor.send(.available)
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertEqual(recoveryCount, 1)
    }

    func testStartingTwiceDoesNotStartTwoMonitors() {
        let monitor = TestNetworkPathMonitor()
        let observer = NetworkPathObserver(
            monitor: monitor,
            makeRecoveryCandidate: { true }
        )

        observer.start { _ in }
        observer.start { _ in }

        XCTAssertEqual(monitor.startCount, 1)
    }

    func testRecoveryCarriesCandidateCapturedBeforeSettling() async throws {
        let monitor = TestNetworkPathMonitor()
        let candidateSource = TestRecoveryCandidateSource("owner-a|session-a")
        let observer = NetworkPathObserver(
            monitor: monitor,
            settlingDelay: .milliseconds(200),
            makeRecoveryCandidate: { candidateSource.value }
        )
        var recoveredCandidate: String?

        observer.start { candidate in
            recoveredCandidate = candidate
        }
        monitor.send(.unavailable)
        monitor.send(.available)
        candidateSource.value = "owner-b|session-b"
        try await Task.sleep(for: .milliseconds(400))

        XCTAssertEqual(recoveredCandidate, "owner-a|session-a")
    }

    func testInactiveSceneCannotCreateRecoveryCandidate() {
        let activity = NetworkRecoveryActivity()

        let candidate = activity.makeCandidate { true }

        XCTAssertNil(candidate)
    }

    func testSceneDeactivationInvalidatesCandidateAfterReactivation() {
        let activity = NetworkRecoveryActivity()
        activity.setActive(true)
        let candidate = activity.makeCandidate { true }
        var recoveryCount = 0

        activity.setActive(false)
        activity.setActive(true)
        if let candidate {
            activity.performIfCurrent(candidate) { _ in
                recoveryCount += 1
            }
        }

        XCTAssertEqual(recoveryCount, 0)
    }
}

@MainActor
private final class TestRecoveryCandidateSource {
    var value: String

    init(_ value: String) {
        self.value = value
    }
}

@MainActor
private final class TestNetworkPathMonitor: NetworkPathMonitoring {
    private var receiveStatus: (@MainActor @Sendable (NetworkAvailability) -> Void)?
    private(set) var startCount = 0

    func start(
        receiveStatus: @escaping @MainActor @Sendable (NetworkAvailability) -> Void
    ) {
        startCount += 1
        self.receiveStatus = receiveStatus
    }

    func send(_ status: NetworkAvailability) {
        receiveStatus?(status)
    }
}
