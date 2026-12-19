import Foundation
import SwiftData

@MainActor
public final class LastKnownSyncOwnerTokenStore {
    public static let standard = LastKnownSyncOwnerTokenStore()

    private let userDefaults: UserDefaults
    private let key: String

    init(
        userDefaults: UserDefaults = .standard,
        key: String = "lastKnownSyncOwnerTokenIdentifier"
    ) {
        self.userDefaults = userDefaults
        self.key = key
    }

    var ownerTokenIdentifier: String? {
        get {
            userDefaults.string(forKey: key)
        }
        set {
            guard let newValue, !newValue.isEmpty else {
                userDefaults.removeObject(forKey: key)
                return
            }
            userDefaults.set(newValue, forKey: key)
        }
    }

    func clear() {
        ownerTokenIdentifier = nil
    }
}

@MainActor
@Observable
public final class SyncScheduler {
    private static let incompleteSyncFailureMessage = "Cloud sync could not finish."

    public enum FailureReason: Equatable {
        case failedOutboxPush
        case incompleteRemotePull
        case syncError
    }

    enum FailureOrigin: Equatable {
        case remotePull
        case unknown
    }

    public struct Failure: Equatable {
        public let message: String
        public let occurredAt: Date
        public let reason: FailureReason
        let origin: FailureOrigin

        init(
            message: String,
            occurredAt: Date,
            reason: FailureReason,
            origin: FailureOrigin = .unknown
        ) {
            self.message = message
            self.occurredAt = occurredAt
            self.reason = reason
            self.origin = origin
        }
    }

    public struct TransientCondition: Equatable {
        public let errorCode: SyncStableErrorCode
        public let occurredAt: Date
    }

    public var currentOwnerTokenIdentifier: String? {
        didSet {
            if let currentOwnerTokenIdentifier {
                lastKnownOwnerTokenStore.ownerTokenIdentifier = currentOwnerTokenIdentifier
                signedOutOwnerData = nil
                isSignedOutReminderDismissed = false
                signedOutReminderStore.clear()
            }
            guard oldValue != currentOwnerTokenIdentifier else { return }
            observability.setCurrentOwner(currentOwnerTokenIdentifier)
            cancelInFlightSync()
            clearRuntimeStateForOwnerChange()
        }
    }
    public private(set) var requestCount = 0
    /// When the running sync started, or nil when no sync is running.
    public private(set) var syncStartedAt: Date?
    public var isSyncing: Bool { syncStartedAt != nil }
    public private(set) var hasQueuedSyncRequest = false
    public private(set) var lastSyncedAt: Date?
    public private(set) var lastFailure: Failure?
    public private(set) var lastTransientCondition: TransientCondition?
    private(set) var isDeletionModeEnabled = false
    private(set) var isCloudSyncAuthorized = true
    public private(set) var networkAvailability: NetworkAvailability = .unknown
    private(set) var recoveryInvalidationGeneration: UInt = 0
    public private(set) var signedOutOwnerData: SignedOutOwnerData?
    public private(set) var isSignedOutReminderDismissed: Bool

    private var coordinator: SyncCoordinator?
    private var modelContext: ModelContext?
    private var syncTask: Task<Void, Never>?
    private var needsSync = false
    private let lastKnownOwnerTokenStore: LastKnownSyncOwnerTokenStore
    private let signedOutReminderStore: SignedOutReminderStore
    let observability: any SyncObserving

    public init(
        coordinator: SyncCoordinator? = nil,
        modelContext: ModelContext? = nil,
        lastKnownOwnerTokenStore: LastKnownSyncOwnerTokenStore = .standard,
        signedOutReminderStore: SignedOutReminderStore = .standard,
        observability: any SyncObserving = DisabledSyncObservability.shared
    ) {
        self.coordinator = coordinator
        self.modelContext = modelContext
        self.lastKnownOwnerTokenStore = lastKnownOwnerTokenStore
        self.signedOutReminderStore = signedOutReminderStore
        isSignedOutReminderDismissed = signedOutReminderStore.isDismissed
        self.observability = observability
    }

    public func configure(coordinator: SyncCoordinator, modelContext: ModelContext) {
        self.coordinator = coordinator
        self.modelContext = modelContext
    }

    public func configure(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    var hasUnfinishedSyncWork: Bool {
        guard let currentOwnerTokenIdentifier else { return false }
        if hasQueuedSyncRequest {
            return true
        }
        guard let modelContext else { return false }

        return activeV1OutboxEntries(
            ownerTokenIdentifier: currentOwnerTokenIdentifier,
            context: modelContext
        ).contains { entry in
            if entry.ownerTokenIdentifier == currentOwnerTokenIdentifier {
                return true
            }
            return (try? SyncOutboxClaimEligibility.canClaim(
                entry: entry,
                ownerTokenIdentifier: currentOwnerTokenIdentifier,
                context: modelContext
            )) == true
        }
    }

    var shouldAttemptNetworkRecovery: Bool {
        hasUnfinishedSyncWork || lastTransientCondition != nil
    }

    public func requestSync() {
        requestSync(isRetry: false)
    }

    private func requestSync(isRetry: Bool) {
        requestCount += 1
        observability.record(.syncRequested(isRetry: isRetry))
        guard !isDeletionModeEnabled else {
            observability.record(.transient(phase: .scheduler, errorCode: .deletionMode))
            return
        }
        guard currentOwnerTokenIdentifier != nil else {
            observability.record(.transient(phase: .ownership, errorCode: .noCurrentOwner))
            return
        }
        guard isCloudSyncAuthorized else {
            observability.record(.transient(phase: .scheduler, errorCode: .authorizationUnavailable))
            needsSync = true
            hasQueuedSyncRequest = true
            return
        }
        guard let coordinator, let modelContext else { return }
        guard syncTask == nil else {
            needsSync = true
            hasQueuedSyncRequest = true
            return
        }

        startSyncTask(coordinator: coordinator, modelContext: modelContext)
    }

    func requestSyncOnAppForeground() {
        guard !isDeletionModeEnabled else { return }
        guard isCloudSyncAuthorized else { return }
        guard currentOwnerTokenIdentifier != nil else { return }
        guard coordinator != nil, modelContext != nil else { return }

        requestSync()
    }

    /// The manual Retry. Also sends blocked and backed-off changes again,
    /// with a fresh rejection count.
    func retrySync() {
        if let currentOwnerTokenIdentifier, let modelContext {
            let requeued = (try? SyncOutboxRecorder().retryRejectedEntries(
                ownerTokenIdentifier: currentOwnerTokenIdentifier,
                context: modelContext
            )) ?? 0
            if requeued > 0 {
                try? modelContext.save()
            }
        }
        requestSync(isRetry: true)
    }

    public func pauseCloudSync() {
        guard isCloudSyncAuthorized else { return }
        let shouldQueueSync = syncTask != nil || needsSync
        isCloudSyncAuthorized = false
        cancelInFlightSync()
        if shouldQueueSync {
            needsSync = true
            hasQueuedSyncRequest = true
        }
    }

    func authorizeCloudSync() {
        isCloudSyncAuthorized = true
    }

    public func updateNetworkAvailability(_ availability: NetworkAvailability) {
        networkAvailability = availability
    }

    func beginDeletionMode() {
        invalidateRecoveryAttempts()
        isDeletionModeEnabled = true
        cancelInFlightSync()
        clearRuntimeStateForOwnerChange()
    }

    func endDeletionMode() {
        isDeletionModeEnabled = false
    }

    func recoverAfterFailedAccountDeletion() {
        guard let currentOwnerTokenIdentifier, let modelContext else {
            endDeletionMode()
            return
        }

        let recorder = SyncOutboxRecorder()
        try? recorder.enqueueOwnedV1SyncableRecords(
            ownerTokenIdentifier: currentOwnerTokenIdentifier,
            context: modelContext,
            now: .now
        )
        try? modelContext.save()
        endDeletionMode()
        requestSync()
    }

    func resetAfterDataDeletion() {
        invalidateRecoveryAttempts()
        isDeletionModeEnabled = false
        lastKnownOwnerTokenStore.clear()
        currentOwnerTokenIdentifier = nil
        signedOutOwnerData = nil
        signedOutReminderStore.ownerTokenIdentifier = nil
        cancelInFlightSync()
        clearRuntimeStateForOwnerChange()
    }

    @discardableResult
    func restoreLastKnownOwnerTokenIdentifier() -> Bool {
        restoreLastKnownOwnerTokenIdentifier(where: { _ in true })
    }

    @discardableResult
    func restoreLastKnownOwnerTokenIdentifier(matchingOwnerSubject ownerSubject: String) -> Bool {
        restoreLastKnownOwnerTokenIdentifier { ownerTokenIdentifier in
            Self.ownerTokenIdentifier(ownerTokenIdentifier, matchesSubject: ownerSubject)
        }
    }

    @discardableResult
    public func activateValidatedOwnerTokenIdentifier(_ ownerTokenIdentifier: String) -> Bool {
        guard !ownerTokenIdentifier.isEmpty else {
            return false
        }

        activateOwnerTokenIdentifier(ownerTokenIdentifier)
        return true
    }

    private func restoreLastKnownOwnerTokenIdentifier(where isAllowedOwner: (String) -> Bool) -> Bool {
        let cachedOwnerTokenIdentifier = lastKnownOwnerTokenStore.ownerTokenIdentifier
        let ownerTokenIdentifier: String?
        if let cachedOwnerTokenIdentifier, isAllowedOwner(cachedOwnerTokenIdentifier) {
            ownerTokenIdentifier = cachedOwnerTokenIdentifier
        } else if let inferredOwnerTokenIdentifier = inferSingleLocalOwnerTokenIdentifier(),
                  isAllowedOwner(inferredOwnerTokenIdentifier) {
            ownerTokenIdentifier = inferredOwnerTokenIdentifier
        } else {
            ownerTokenIdentifier = nil
        }

        guard let ownerTokenIdentifier else {
            return false
        }

        activateOwnerTokenIdentifier(ownerTokenIdentifier)
        return true
    }

    func enterSignedOutMode() {
        let signedOutOwnerCandidates = [
            currentOwnerTokenIdentifier,
            lastKnownOwnerTokenStore.ownerTokenIdentifier,
            signedOutReminderStore.ownerTokenIdentifier,
        ]
        invalidateRecoveryAttempts()
        lastKnownOwnerTokenStore.clear()
        currentOwnerTokenIdentifier = nil
        seedDefaultsForLocalMode()
        signedOutOwnerData = modelContext.flatMap { modelContext in
            SignedOutOwnerData.find(
                in: modelContext,
                preferredOwnerTokenIdentifiers: signedOutOwnerCandidates,
                localOwnerTokenIdentifiers: localOwnerTokenIdentifiers
            )
        }
        signedOutReminderStore.ownerTokenIdentifier = signedOutOwnerData?.ownerTokenIdentifier
    }

    public func dismissSignedOutReminder() {
        isSignedOutReminderDismissed = true
        signedOutReminderStore.isDismissed = true
    }

    func seedDefaultsForCurrentOwner() {
        guard let currentOwnerTokenIdentifier, let modelContext else { return }
        let hasBootstrapped = (try? SyncCursorState.state(
            for: currentOwnerTokenIdentifier,
            context: modelContext
        ).hasBootstrappedSettingsExercises) ?? true
        try? SeedDataService.seedIfNeeded(
            context: modelContext,
            ownerTokenIdentifier: currentOwnerTokenIdentifier,
            claimOwnerlessVisibleDefaults: !hasBootstrapped
        )
    }

    func seedDefaultsForLocalMode() {
        guard let modelContext else { return }
        try? SeedDataService.seedIfNeeded(context: modelContext)
    }

    private func inferSingleLocalOwnerTokenIdentifier() -> String? {
        let owners = localOwnerTokenIdentifiers()

        return owners.count == 1 ? owners.first : nil
    }

    private func localOwnerTokenIdentifiers() -> Set<String> {
        guard let modelContext else { return [] }

        var owners = Set<String>()
        if let cursorStates = try? modelContext.fetch(FetchDescriptor<SyncCursorState>()) {
            owners.formUnion(cursorStates.map(\.ownerTokenIdentifier))
        }
        if let settings = try? modelContext.fetch(FetchDescriptor<UserSettings>()) {
            owners.formUnion(settings.compactMap { settings in
                settings.isDeleted ? nil : settings.syncOwnerTokenIdentifier
            })
        }
        if let exercises = try? modelContext.fetch(FetchDescriptor<Exercise>()) {
            owners.formUnion(exercises.compactMap { exercise in
                exercise.isDeleted ? nil : exercise.syncOwnerTokenIdentifier
            })
        }
        if let sessions = try? modelContext.fetch(FetchDescriptor<WorkoutSession>()) {
            owners.formUnion(sessions.compactMap { session in
                session.isDeleted ? nil : session.syncOwnerTokenIdentifier
            })
        }

        return owners
    }

    private func activateOwnerTokenIdentifier(_ ownerTokenIdentifier: String) {
        lastKnownOwnerTokenStore.ownerTokenIdentifier = ownerTokenIdentifier
        currentOwnerTokenIdentifier = ownerTokenIdentifier
        seedDefaultsForCurrentOwner()
    }

    private static func ownerTokenIdentifier(_ ownerTokenIdentifier: String, matchesSubject subject: String) -> Bool {
        guard !subject.isEmpty,
              let separatorIndex = ownerTokenIdentifier.lastIndex(of: "|") else {
            return false
        }

        let subjectStartIndex = ownerTokenIdentifier.index(after: separatorIndex)
        guard subjectStartIndex < ownerTokenIdentifier.endIndex else {
            return false
        }

        return String(ownerTokenIdentifier[subjectStartIndex...]) == subject
    }

    public func recordFailureForTesting(message: String, at date: Date = .now, reason: FailureReason = .syncError) {
        lastFailure = Failure(message: message, occurredAt: date, reason: reason)
    }

    private func cancelInFlightSync() {
        guard let syncTask else { return }
        needsSync = false
        syncTask.cancel()
    }

    private func invalidateRecoveryAttempts() {
        recoveryInvalidationGeneration &+= 1
    }

    private func clearRuntimeStateForOwnerChange() {
        needsSync = false
        hasQueuedSyncRequest = false
        syncStartedAt = nil
        lastSyncedAt = nil
        lastFailure = nil
        lastTransientCondition = nil
    }

    private func startSyncTask(coordinator: SyncCoordinator, modelContext: ModelContext) {
        lastTransientCondition = nil
        syncTask = Task { @MainActor in
            var continuesBatchedSync = false
            while true {
                // A pass queued by a new change restarts the clock, so a chain
                // of quick syncs never reads as one long-running sync.
                if !continuesBatchedSync {
                    syncStartedAt = .now
                }
                continuesBatchedSync = false
                needsSync = false
                hasQueuedSyncRequest = false
                let syncOwnerTokenIdentifier = currentOwnerTokenIdentifier
                do {
                    let result = try await coordinator.run(ownerTokenIdentifier: syncOwnerTokenIdentifier, context: modelContext)
                    guard !Task.isCancelled, currentOwnerTokenIdentifier == syncOwnerTokenIdentifier else {
                        break
                    }
                    if let transientCondition = result.transientCondition {
                        lastTransientCondition = TransientCondition(
                            errorCode: transientCondition,
                            occurredAt: .now
                        )
                        observability.record(.transient(
                            phase: .push,
                            errorCode: transientCondition
                        ))
                    }
                    if result.hasMorePendingEntries {
                        if !result.hasIncompleteRemotePull {
                            clearResolvedRetryFailureAfterCompletedInitialPull(
                                ownerTokenIdentifier: syncOwnerTokenIdentifier,
                                context: modelContext
                            )
                        }
                        needsSync = true
                        continuesBatchedSync = true
                    } else if hasFailedActiveV1OutboxEntries(
                        ownerTokenIdentifier: syncOwnerTokenIdentifier,
                        context: modelContext
                    ) {
                        if result.transientCondition == nil || lastFailure?.reason != .failedOutboxPush {
                            lastFailure = Failure(
                                message: Self.incompleteSyncFailureMessage,
                                occurredAt: .now,
                                reason: .failedOutboxPush
                            )
                        }
                        if result.transientCondition == nil {
                            recordDurableFailure(
                                reason: .failedOutboxPush,
                                ownerTokenIdentifier: syncOwnerTokenIdentifier,
                                context: modelContext
                            )
                        }
                        break
                    } else if result.hasIncompleteRemotePull {
                        lastFailure = Failure(
                            message: Self.incompleteSyncFailureMessage,
                            occurredAt: .now,
                            reason: .incompleteRemotePull
                        )
                        recordDurableFailure(
                            reason: .incompleteRemotePull,
                            ownerTokenIdentifier: syncOwnerTokenIdentifier,
                            context: modelContext
                        )
                        break
                    } else if result.transientCondition != nil {
                        clearResolvedRetryFailureAfterCompletedInitialPull(
                            ownerTokenIdentifier: syncOwnerTokenIdentifier,
                            context: modelContext
                        )
                        break
                    } else {
                        lastSyncedAt = .now
                        lastFailure = nil
                    }
                } catch is CancellationError {
                    if currentOwnerTokenIdentifier == syncOwnerTokenIdentifier {
                        observability.record(.transient(
                            phase: .scheduler,
                            errorCode: .cancelled
                        ))
                    }
                    break
                } catch let interruption as SyncPullInterruption {
                    guard !Task.isCancelled, currentOwnerTokenIdentifier == syncOwnerTokenIdentifier else {
                        break
                    }
                    if interruption.hasIncompleteInitialPull {
                        lastFailure = Failure(
                            message: Self.incompleteSyncFailureMessage,
                            occurredAt: .now,
                            reason: .incompleteRemotePull
                        )
                        recordDurableFailure(
                            reason: .incompleteRemotePull,
                            ownerTokenIdentifier: syncOwnerTokenIdentifier,
                            context: modelContext
                        )
                    } else if interruption.didCompleteInitialPull {
                        clearResolvedRetryFailureAfterCompletedInitialPull(
                            ownerTokenIdentifier: syncOwnerTokenIdentifier,
                            context: modelContext
                        )
                    }
                    lastTransientCondition = TransientCondition(
                        errorCode: interruption.transientCondition,
                        occurredAt: .now
                    )
                    observability.record(.transient(
                        phase: .pull,
                        errorCode: interruption.transientCondition
                    ))
                    break
                } catch {
                    guard !Task.isCancelled, currentOwnerTokenIdentifier == syncOwnerTokenIdentifier else {
                        break
                    }
                    if let transientCondition = TransientSyncConditionClassifier.errorCode(for: error) {
                        lastTransientCondition = TransientCondition(
                            errorCode: transientCondition,
                            occurredAt: .now
                        )
                        observability.record(.transient(
                            phase: .pull,
                            errorCode: transientCondition
                        ))
                        break
                    }
                    let failureOrigin: FailureOrigin
                    if let coordinatorError = error as? SyncCoordinatorError,
                       case .remotePullFailed = coordinatorError {
                        failureOrigin = .remotePull
                    } else {
                        failureOrigin = .unknown
                    }
                    lastFailure = Failure(
                        message: error.localizedDescription,
                        occurredAt: .now,
                        reason: .syncError,
                        origin: failureOrigin
                    )
                    recordDurableFailure(
                        reason: .syncError,
                        ownerTokenIdentifier: syncOwnerTokenIdentifier,
                        context: modelContext
                    )
                    break
                }
                if Task.isCancelled {
                    break
                }
                guard needsSync else { break }
                await Task.yield()
            }

            let hasValidQueuedSync = needsSync
                && currentOwnerTokenIdentifier != nil
                && !isDeletionModeEnabled
            let shouldStartQueuedSync = hasValidQueuedSync && isCloudSyncAuthorized
            syncStartedAt = nil
            syncTask = nil
            if shouldStartQueuedSync {
                needsSync = false
                hasQueuedSyncRequest = false
                startSyncTask(coordinator: coordinator, modelContext: modelContext)
            } else if hasValidQueuedSync {
                hasQueuedSyncRequest = true
            } else {
                needsSync = false
                hasQueuedSyncRequest = false
            }
        }
    }

    private func clearResolvedRetryFailureAfterCompletedInitialPull(
        ownerTokenIdentifier: String?,
        context: ModelContext
    ) {
        let hasFailedOutboxEntries = hasFailedActiveV1OutboxEntries(
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context
        )
        switch lastFailure?.reason {
        case .failedOutboxPush:
            if !hasFailedOutboxEntries {
                lastFailure = nil
            }
        case .incompleteRemotePull:
            if !hasFailedOutboxEntries {
                lastFailure = nil
            }
        case .syncError:
            if lastFailure?.origin == .remotePull && !hasFailedOutboxEntries {
                lastFailure = nil
            }
        case nil:
            break
        }
    }

    private func hasFailedActiveV1OutboxEntries(
        ownerTokenIdentifier: String?,
        context: ModelContext
    ) -> Bool {
        !failedActiveV1OutboxEntries(
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context
        ).isEmpty
    }

    private func failedActiveV1OutboxEntries(
        ownerTokenIdentifier: String?,
        context: ModelContext
    ) -> [SyncOutboxEntry] {
        activeV1OutboxEntries(
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context
        ).filter { $0.status == .failed }
    }

    private func activeV1OutboxEntries(
        ownerTokenIdentifier: String?,
        context: ModelContext
    ) -> [SyncOutboxEntry] {
        guard let ownerTokenIdentifier else { return [] }
        let entries = (try? context.fetch(FetchDescriptor<SyncOutboxEntry>(
            predicate: #Predicate { entry in
                entry.ownerTokenIdentifier == ownerTokenIdentifier
                    || entry.ownerTokenIdentifier == nil
            }
        ))) ?? []
        return entries.filter { entry in
            entry.isActive && entry.entityKind?.isV1Synced == true
        }
    }

    private func recordDurableFailure(
        reason: FailureReason,
        ownerTokenIdentifier: String?,
        context: ModelContext
    ) {
        let failedEntry: SyncOutboxEntry? = if reason == .failedOutboxPush {
            failedActiveV1OutboxEntries(
                ownerTokenIdentifier: ownerTokenIdentifier,
                context: context
            ).min { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        } else {
            nil
        }
        let failureClassification: (
            phase: SyncObservationPhase,
            category: SyncFailureCategory,
            errorCode: SyncStableErrorCode
        ) = switch reason {
        case .failedOutboxPush:
            (.push, .outbox, .failedOutboxPush)
        case .incompleteRemotePull:
            (.pull, .remotePull, .incompleteRemotePull)
        case .syncError:
            (.scheduler, .syncRun, .syncRunFailed)
        }
        observability.record(.durableFailure(DurableSyncFailure(
            phase: failureClassification.phase,
            entityKind: failedEntry?.entityKind,
            operation: failedEntry?.operation,
            category: failureClassification.category,
            errorCode: failureClassification.errorCode,
            counts: observationCounts(
                ownerTokenIdentifier: ownerTokenIdentifier,
                context: context,
                attempt: failedEntry?.attemptCount ?? 0
            )
        )))
    }

    private func observationCounts(
        ownerTokenIdentifier: String?,
        context: ModelContext,
        attempt: Int = 0
    ) -> SyncObservationCounts {
        let entries = activeV1OutboxEntries(
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context
        )
        return SyncObservationCounts(
            attempt: attempt,
            pending: entries.count,
            failed: entries.filter { $0.status == .failed }.count
        )
    }
}
