import BarosCore
import Foundation
import HealthKit

/// The Watch's HealthKit workout session: the one running, and the last one HealthKit is still closing.
@MainActor
final class WatchHealthSession: NSObject {
    struct Recovered {
        /// `nil` when HealthKit doesn't know when the workout began.
        let startDate: Date?
    }

    private static let stopTimeout: Duration = .seconds(10)

    var onFailure: ((AppleHealthWatchFailure) -> Void)?
    var onHeartRate: ((_ beatsPerMinute: Int, _ measuredAt: Date?) -> Void)?
    /// Messages from the iPhone over the mirrored session.
    var onRemoteData: (([Data]) -> Void)?

    /// The running session, which messages to the iPhone travel over.
    private(set) var session: HKWorkoutSession?
    private let healthStore = HKHealthStore()
    /// The last session this app ended. HealthKit closes it asynchronously, and a new session started
    /// before it reaches `.ended` can fail to start or to mirror.
    private var closingSession: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var isStopped = false

    /// Waits until HealthKit has closed the last session, or until `deadline`.
    func waitForClosingSession(until deadline: ContinuousClock.Instant) async {
        let clock = ContinuousClock()
        while let closing = closingSession, closing.state != .ended, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        closingSession = nil
    }

    /// Creates and starts a session. Throws when HealthKit refuses.
    func start(_ configuration: HKWorkoutConfiguration, at startedAt: Date) throws {
        let session = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
        let builder = session.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: configuration)
        adopt(session, builder)
        session.prepare()
        session.startActivity(with: startedAt)
    }

    /// Mirroring can fail briefly while the previous mirrored session tears down; one retry covers it.
    /// `false` if both attempts fail or the session is replaced meanwhile.
    func startMirroring() async -> Bool {
        guard let session else { return false }
        for attempt in 0..<2 {
            guard self.session === session else { return false }
            do {
                try await session.startMirroringToCompanionDevice()
                return true
            } catch {
                WatchDiagnostics.log("launch: mirroring attempt \(attempt + 1) failed: \(error)")
                if attempt == 0 { try? await Task.sleep(for: .seconds(1)) }
            }
        }
        return false
    }

    /// Reattaches a session that outlived the app. `nil` if none did.
    func recover() async -> Recovered? {
        guard let session = try? await healthStore.recoverActiveWorkoutSession() else { return nil }
        let builder = session.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: session.workoutConfiguration)
        adopt(session, builder)
        isStopped = session.state == .stopped
        return Recovered(startDate: builder.startDate)
    }

    /// One attempt, for a recovered session; it records either way.
    func mirrorRecoveredSession() async {
        try? await session?.startMirroringToCompanionDevice()
    }

    /// Begins collection at the workout's start and tags the workout with its Baros sync identity, on the
    /// session running now even if another replaces it meanwhile.
    func setUp(startedAt: Date, workoutID: UUID, syncVersion: Int64) -> Task<AppleHealthWatchFailure?, Never> {
        let builder = builder
        return Task {
            guard let builder else { return .missingSession }
            do {
                try await builder.beginCollection(at: startedAt)
            } catch {
                return .beginCollection
            }
            do {
                try await builder.addMetadata([
                    HKMetadataKeySyncIdentifier: AppleHealthSyncIdentifier.make(for: workoutID),
                    HKMetadataKeySyncVersion: NSNumber(value: syncVersion),
                ])
                return nil
            } catch {
                return .addMetadata
            }
        }
    }

    /// Stops at `endedAt`, saves, and ends the session. Only the failing step leaves the Watch.
    func finish(at endedAt: Date) async -> Result<AppleHealthWatchOutcome, AppleHealthWatchFailure> {
        guard let session, let builder else { return .failure(.missingSession) }
        session.stopActivity(with: endedAt)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: Self.stopTimeout)
        while !isStopped, session.state != .stopped, session.state != .ended, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let result: Result<AppleHealthWatchOutcome, AppleHealthWatchFailure>
        if isStopped || session.state == .stopped {
            var step = AppleHealthWatchFailure.endCollection
            do {
                try await builder.endCollection(at: endedAt)
                step = .finish
                result = .success(try await builder.finishWorkout() == nil ? .savedWhileLocked : .saved)
            } catch {
                result = .failure(step)
            }
        } else {
            result = .failure(session.state == .ended ? .session : .stopTimedOut)
        }
        session.end()
        closingSession = session
        if case .failure = result { builder.discardWorkout() }
        // Only let go of the session this finish started with.
        if self.session === session {
            self.session = nil
            self.builder = nil
        }
        return result
    }

    /// Whether Health on this Watch has the workout. `nil` while the Watch is locked, when Health can't be read.
    func isSaved(_ workoutID: UUID) async -> Bool? {
        let predicate = HKQuery.predicateForObjects(
            withMetadataKey: HKMetadataKeySyncIdentifier,
            allowedValues: [AppleHealthSyncIdentifier.make(for: workoutID)]
        )
        let descriptor = HKSampleQueryDescriptor(predicates: [.workout(predicate)], sortDescriptors: [], limit: 1)
        do {
            return try await !descriptor.result(for: healthStore).isEmpty
        } catch {
            return (error as? HKError)?.code == .errorDatabaseInaccessible ? nil : false
        }
    }

    /// Ends the session, if any, and discards its data.
    func discard() {
        session?.end()
        closingSession = session
        builder?.discardWorkout()
        session = nil
        builder = nil
    }

    private func adopt(_ session: HKWorkoutSession, _ builder: HKLiveWorkoutBuilder) {
        self.session = session
        self.builder = builder
        session.delegate = self
        builder.delegate = self
        isStopped = false
    }

    private func sessionChanged(_ session: HKWorkoutSession, to state: HKWorkoutSessionState) {
        guard session === self.session else { return }
        if state == .stopped { isStopped = true }
    }

    private func sessionFailed(_ session: HKWorkoutSession, reason: AppleHealthWatchFailure) {
        guard session === self.session else { return }
        onFailure?(reason)
    }

    private func collectedHeartRate(from builder: HKLiveWorkoutBuilder) {
        guard
            builder === self.builder,
            let statistics = builder.statistics(for: HKQuantityType(.heartRate)),
            let quantity = statistics.mostRecentQuantity()
        else { return }
        let beatsPerMinute = Int(quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute())).rounded())
        onHeartRate?(beatsPerMinute, statistics.mostRecentQuantityDateInterval()?.end)
    }
}

extension WatchHealthSession: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {
        Task { @MainActor in self.sessionChanged(workoutSession, to: toState) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        let anotherWorkout = (error as? HKError)?.code == .errorAnotherWorkoutSessionStarted
        Task { @MainActor in self.sessionFailed(workoutSession, reason: anotherWorkout ? .anotherWorkout : .session) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        Task { @MainActor in self.onRemoteData?(data) }
    }
}

extension WatchHealthSession: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        guard collectedTypes.contains(HKQuantityType(.heartRate)) else { return }
        Task { @MainActor in self.collectedHeartRate(from: workoutBuilder) }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
}
