import Foundation
import Network

public enum NetworkAvailability: Equatable, Sendable {
    case unknown
    case available
    case requiresConnection
    case unavailable
}

@MainActor
public final class NetworkRecoveryActivity {
    public init() {}

    public struct Candidate<Value> {
        fileprivate let generation: UInt
        let value: Value
    }

    private(set) var isActive = false
    private var generation: UInt = 0

    public func setActive(_ isActive: Bool) {
        if self.isActive, !isActive {
            generation &+= 1
        }
        self.isActive = isActive
    }

    public func makeCandidate<Value>(
        _ makeValue: () -> Value?
    ) -> Candidate<Value>? {
        guard isActive, let value = makeValue() else { return nil }
        return Candidate(generation: generation, value: value)
    }

    public func performIfCurrent<Value>(
        _ candidate: Candidate<Value>,
        _ action: (Value) -> Void
    ) {
        guard isActive, candidate.generation == generation else { return }
        action(candidate.value)
    }
}

@MainActor
public protocol NetworkPathMonitoring: AnyObject {
    func start(
        receiveStatus: @escaping @MainActor @Sendable (NetworkAvailability) -> Void
    )
}

@MainActor
public final class SystemNetworkPathMonitor: NetworkPathMonitoring {
    public init() {}

    private let queue = DispatchQueue(label: "com.tatooles.baros.network-path")
    private var monitor: NWPathMonitor?
    private var statusContinuation: AsyncStream<NetworkAvailability>.Continuation?
    private var deliveryTask: Task<Void, Never>?

    public func start(
        receiveStatus: @escaping @MainActor @Sendable (NetworkAvailability) -> Void
    ) {
        let statuses = AsyncStream<NetworkAvailability>.makeStream()
        statusContinuation = statuses.continuation
        deliveryTask = Task { @MainActor in
            for await status in statuses.stream {
                guard !Task.isCancelled else { break }
                receiveStatus(status)
            }
        }

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let status: NetworkAvailability = switch path.status {
            case .satisfied:
                .available
            case .unsatisfied:
                .unavailable
            case .requiresConnection:
                .requiresConnection
            @unknown default:
                .unavailable
            }
            statuses.continuation.yield(status)
        }
        self.monitor = monitor
        monitor.start(queue: queue)
    }

    deinit {
        monitor?.cancel()
        statusContinuation?.finish()
        deliveryTask?.cancel()
    }
}

@MainActor
public final class NetworkPathObserver<RecoveryCandidate> {
    private let monitor: any NetworkPathMonitoring
    private let settlingDelay: Duration
    private let makeRecoveryCandidate: @MainActor () -> RecoveryCandidate?
    private var latestStatus: NetworkAvailability?
    private var settlingTask: Task<Void, Never>?
    private var isStarted = false

    public init(
        monitor: any NetworkPathMonitoring = SystemNetworkPathMonitor(),
        settlingDelay: Duration = .milliseconds(500),
        makeRecoveryCandidate: @MainActor @escaping () -> RecoveryCandidate?
    ) {
        self.monitor = monitor
        self.settlingDelay = settlingDelay
        self.makeRecoveryCandidate = makeRecoveryCandidate
    }

    public func start(
        onAvailabilityChange: @escaping @MainActor (NetworkAvailability) -> Void = { _ in },
        onNetworkRecovery: @escaping @MainActor (RecoveryCandidate) -> Void
    ) {
        guard !isStarted else { return }
        isStarted = true

        monitor.start { [weak self] status in
            guard let self else { return }
            handle(
                status,
                onAvailabilityChange: onAvailabilityChange,
                onNetworkRecovery: onNetworkRecovery
            )
        }
    }

    private func handle(
        _ status: NetworkAvailability,
        onAvailabilityChange: @escaping @MainActor (NetworkAvailability) -> Void,
        onNetworkRecovery: @escaping @MainActor (RecoveryCandidate) -> Void
    ) {
        guard status != latestStatus else { return }

        let previousStatus = latestStatus
        latestStatus = status
        onAvailabilityChange(status)
        settlingTask?.cancel()
        settlingTask = nil

        guard status == .available,
              previousStatus == .unavailable || previousStatus == .requiresConnection,
              let recoveryCandidate = makeRecoveryCandidate() else {
            return
        }

        settlingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: settlingDelay)
            guard !Task.isCancelled, latestStatus == .available else { return }
            settlingTask = nil
            onNetworkRecovery(recoveryCandidate)
        }
    }
}
