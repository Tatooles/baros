import Foundation

@MainActor
public protocol SyncAuthenticationClient: AnyObject {
    func loginFromCache() async -> Result<String, Error>
    func logout() async
}

private struct AuthenticatedStateCorrelation {
    struct Key: Hashable {
        let ownerTokenIdentifier: String
        let sessionIdentifier: String
    }

    private struct PendingState {
        var count: Int
        var expiresAt: Date
    }

    private let pendingLifetime: TimeInterval
    private var earlyStates: [Key: Int] = [:]
    private var pendingStates: [Key: PendingState] = [:]

    init(pendingLifetime: TimeInterval) {
        self.pendingLifetime = pendingLifetime
    }

    mutating func shouldDefer(
        key: Key,
        hasRecoveryForSession: Bool,
        now: Date
    ) -> Bool {
        discardExpiredPendingStates(now: now)
        if Self.consume(key, from: &pendingStates) {
            return true
        }
        guard hasRecoveryForSession else { return false }

        earlyStates[key, default: 0] += 1
        return true
    }

    mutating func registerRecoveryAuthentication(key: Key, now: Date) {
        discardExpiredPendingStates(now: now)
        guard !Self.consume(key, from: &earlyStates) else { return }

        let expiresAt = now.addingTimeInterval(pendingLifetime)
        if var pendingState = pendingStates[key] {
            pendingState.count += 1
            pendingState.expiresAt = expiresAt
            pendingStates[key] = pendingState
        } else {
            pendingStates[key] = PendingState(count: 1, expiresAt: expiresAt)
        }
    }

    mutating func finishRecovery(
        sessionIdentifier: String,
        stillHasRecoveryForSession: Bool,
        now: Date
    ) {
        discardExpiredPendingStates(now: now)
        guard !stillHasRecoveryForSession else { return }
        earlyStates = earlyStates.filter { key, _ in
            key.sessionIdentifier != sessionIdentifier
        }
    }

    mutating func keepOnlySession(_ sessionIdentifier: String?, now: Date) {
        discardExpiredPendingStates(now: now)
        guard let sessionIdentifier else {
            earlyStates.removeAll()
            pendingStates.removeAll()
            return
        }

        earlyStates = earlyStates.filter { key, _ in
            key.sessionIdentifier == sessionIdentifier
        }
        pendingStates = pendingStates.filter { key, _ in
            key.sessionIdentifier == sessionIdentifier
        }
    }

    private mutating func discardExpiredPendingStates(now: Date) {
        pendingStates = pendingStates.filter { _, state in
            state.expiresAt > now
        }
    }

    private static func consume(_ key: Key, from states: inout [Key: Int]) -> Bool {
        guard let count = states[key], count > 0 else { return false }
        if count == 1 {
            states[key] = nil
        } else {
            states[key] = count - 1
        }
        return true
    }

    private static func consume(_ key: Key, from states: inout [Key: PendingState]) -> Bool {
        guard var state = states[key], state.count > 0 else { return false }
        state.count -= 1
        states[key] = state.count == 0 ? nil : state
        return true
    }
}

@MainActor
public final class SyncRecoveryCoordinator {
    public enum Trigger: Equatable {
        case startup
        case appForeground
        case networkRecovery
        case manualRetry
    }

    enum AuthenticatedStateDecision {
        case activate
        case deferSyncToRecovery
        case reject
    }

    private struct ActiveRecovery {
        let id: UUID
        let recoveryInvalidationGeneration: UInt
        let sessionIdentifier: String?
        let task: Task<Bool, Never>
    }

    private struct RecoveryMetadata {
        let sessionIdentifier: String?
    }

    private enum OwnerValidation: Equatable {
        case current
        case unavailable
        case mismatch
    }

    private let authenticationClient: any SyncAuthenticationClient
    private let syncScheduler: SyncScheduler
    private let hasActiveSession: @MainActor () -> Bool
    private let currentSessionIdentifier: @MainActor () -> String?
    private let expectedOwnerTokenIdentifier: @MainActor () -> String?
    private let onRecoveredOwner: @MainActor (String, Trigger) -> Void
    private let now: @MainActor () -> Date
    private var activeRecovery: ActiveRecovery?
    private var inFlightRecoveries: [UUID: RecoveryMetadata] = [:]
    private var authenticatedStateCorrelation: AuthenticatedStateCorrelation
    private var sessionsAwaitingDeferredSync: Set<String> = []

    var willActiveRecoveryRequestSync: Bool {
        guard let activeRecovery else { return false }
        return hasActiveSession()
            && !syncScheduler.isDeletionModeEnabled
            && syncScheduler.recoveryInvalidationGeneration == activeRecovery.recoveryInvalidationGeneration
            && currentSessionIdentifier() == activeRecovery.sessionIdentifier
    }

    init(
        authenticationClient: any SyncAuthenticationClient,
        syncScheduler: SyncScheduler,
        hasActiveSession: @MainActor @escaping () -> Bool,
        currentSessionIdentifier: @MainActor @escaping () -> String? = { nil },
        expectedOwnerTokenIdentifier: @MainActor @escaping () -> String?,
        onRecoveredOwner: @MainActor @escaping (String, Trigger) -> Void,
        pendingAuthenticatedStateLifetime: TimeInterval = 5,
        now: @MainActor @escaping () -> Date = Date.init
    ) {
        self.authenticationClient = authenticationClient
        self.syncScheduler = syncScheduler
        self.hasActiveSession = hasActiveSession
        self.currentSessionIdentifier = currentSessionIdentifier
        self.expectedOwnerTokenIdentifier = expectedOwnerTokenIdentifier
        self.onRecoveredOwner = onRecoveredOwner
        self.now = now
        self.authenticatedStateCorrelation = AuthenticatedStateCorrelation(
            pendingLifetime: pendingAuthenticatedStateLifetime
        )
    }

    func shouldActivateAuthenticatedState(
        ownerTokenIdentifier: String,
        sessionIdentifier: String?
    ) async -> Bool {
        await authenticatedStateDecision(
            ownerTokenIdentifier: ownerTokenIdentifier,
            sessionIdentifier: sessionIdentifier
        ) == .activate
    }

    func authenticatedStateDecision(
        ownerTokenIdentifier: String,
        sessionIdentifier: String?
    ) async -> AuthenticatedStateDecision {
        guard hasActiveSession(), !syncScheduler.isDeletionModeEnabled else {
            return .reject
        }

        switch validateOwnerTokenIdentifier(ownerTokenIdentifier) {
        case .current:
            break
        case .unavailable:
            syncScheduler.observability.record(.transient(
                phase: .ownership,
                errorCode: .authorizationUnavailable
            ))
            return .reject
        case .mismatch:
            recordOwnerMismatch()
            await rejectInstalledAuthentication()
            return .reject
        }

        guard let sessionIdentifier else { return .reject }
        let key = AuthenticatedStateCorrelation.Key(
            ownerTokenIdentifier: ownerTokenIdentifier,
            sessionIdentifier: sessionIdentifier
        )
        let hasRecoveryForSession = inFlightRecoveries.values.contains { metadata in
            metadata.sessionIdentifier == sessionIdentifier
        }
        let shouldDefer = authenticatedStateCorrelation.shouldDefer(
            key: key,
            hasRecoveryForSession: hasRecoveryForSession,
            now: now()
        )
        if shouldDefer, hasRecoveryForSession {
            sessionsAwaitingDeferredSync.insert(sessionIdentifier)
        }
        return shouldDefer ? .deferSyncToRecovery : .activate
    }

    func recoverAuthenticationAndRequestSync(for trigger: Trigger) async {
        if let activeRecovery {
            if willActiveRecoveryRequestSync {
                let recovered = await activeRecovery.task.value
                if recovered || trigger != .networkRecovery {
                    return
                }
                guard isRecoveryValid(
                    activeRecovery.recoveryInvalidationGeneration,
                    sessionIdentifier: activeRecovery.sessionIdentifier
                ), syncScheduler.shouldAttemptNetworkRecovery else {
                    return
                }
                if let newerRecovery = self.activeRecovery,
                   newerRecovery.id != activeRecovery.id {
                    _ = await newerRecovery.task.value
                    return
                }
                if self.activeRecovery?.id == activeRecovery.id {
                    self.activeRecovery = nil
                }
            } else {
                activeRecovery.task.cancel()
                self.activeRecovery = nil
            }
        }

        guard hasActiveSession() else {
            syncScheduler.observability.record(.transient(
                phase: .recovery,
                errorCode: .noCurrentOwner
            ))
            return
        }
        guard !syncScheduler.isDeletionModeEnabled else {
            syncScheduler.observability.record(.transient(
                phase: .recovery,
                errorCode: .deletionMode
            ))
            return
        }

        let recoveryID = UUID()
        let recoveryInvalidationGeneration = syncScheduler.recoveryInvalidationGeneration
        let recoverySessionIdentifier = currentSessionIdentifier()
        authenticatedStateCorrelation.keepOnlySession(
            recoverySessionIdentifier,
            now: now()
        )
        if let recoverySessionIdentifier {
            sessionsAwaitingDeferredSync = sessionsAwaitingDeferredSync.filter {
                $0 == recoverySessionIdentifier
            }
        } else {
            sessionsAwaitingDeferredSync.removeAll()
        }
        inFlightRecoveries[recoveryID] = RecoveryMetadata(
            sessionIdentifier: recoverySessionIdentifier
        )
        let task = Task { @MainActor [weak self] in
            guard let self else { return false }
            defer { finishRecovery(recoveryID) }

            guard !Task.isCancelled,
                  isRecoveryValid(
                      recoveryInvalidationGeneration,
                      sessionIdentifier: recoverySessionIdentifier
                  ) else {
                return false
            }
            let result = await authenticationClient.loginFromCache()
            guard case .success(let token) = result else {
                syncScheduler.observability.record(.transient(
                    phase: .recovery,
                    errorCode: .authenticationFailed
                ))
                return false
            }
            guard let ownerTokenIdentifier = await validatedRecoveredOwner(from: token) else {
                return false
            }
            registerAuthenticatedState(
                ownerTokenIdentifier: ownerTokenIdentifier,
                recoveryID: recoveryID
            )
            guard !Task.isCancelled,
                  isRecoveryValid(
                      recoveryInvalidationGeneration,
                      sessionIdentifier: recoverySessionIdentifier
                  ) else {
                return false
            }

            if let recoverySessionIdentifier {
                sessionsAwaitingDeferredSync.remove(recoverySessionIdentifier)
            }
            onRecoveredOwner(ownerTokenIdentifier, trigger)
            return true
        }

        activeRecovery = ActiveRecovery(
            id: recoveryID,
            recoveryInvalidationGeneration: recoveryInvalidationGeneration,
            sessionIdentifier: recoverySessionIdentifier,
            task: task
        )
        _ = await task.value
        if activeRecovery?.id == recoveryID {
            activeRecovery = nil
        }
    }

    private func isRecoveryValid(
        _ recoveryInvalidationGeneration: UInt,
        sessionIdentifier: String?
    ) -> Bool {
        hasActiveSession()
            && !syncScheduler.isDeletionModeEnabled
            && syncScheduler.recoveryInvalidationGeneration == recoveryInvalidationGeneration
            && currentSessionIdentifier() == sessionIdentifier
    }

    private func registerAuthenticatedState(
        ownerTokenIdentifier: String,
        recoveryID: UUID
    ) {
        guard let sessionIdentifier = inFlightRecoveries[recoveryID]?.sessionIdentifier else {
            return
        }
        let key = AuthenticatedStateCorrelation.Key(
            ownerTokenIdentifier: ownerTokenIdentifier,
            sessionIdentifier: sessionIdentifier
        )
        authenticatedStateCorrelation.registerRecoveryAuthentication(key: key, now: now())
    }

    private func finishRecovery(_ recoveryID: UUID) {
        let sessionIdentifier = inFlightRecoveries.removeValue(forKey: recoveryID)?.sessionIdentifier
        guard let sessionIdentifier else { return }
        let stillHasRecoveryForSession = inFlightRecoveries.values.contains { metadata in
            metadata.sessionIdentifier == sessionIdentifier
        }
        authenticatedStateCorrelation.finishRecovery(
            sessionIdentifier: sessionIdentifier,
            stillHasRecoveryForSession: stillHasRecoveryForSession,
            now: now()
        )
        guard !stillHasRecoveryForSession,
              sessionsAwaitingDeferredSync.remove(sessionIdentifier) != nil else {
            return
        }
        syncScheduler.requestSync()
    }

    private func validatedRecoveredOwner(from token: String) async -> String? {
        guard let ownerTokenIdentifier = ClerkJWTIdentityResolver.ownerTokenIdentifier(from: token) else {
            syncScheduler.observability.record(.transient(
                phase: .recovery,
                errorCode: .authenticationFailed
            ))
            // loginFromCache installs the token on the shared Convex client before
            // returning it, so an unvalidated result must fail closed.
            await rejectInstalledAuthentication()
            return nil
        }
        switch validateOwnerTokenIdentifier(ownerTokenIdentifier) {
        case .current:
            return ownerTokenIdentifier
        case .unavailable:
            syncScheduler.observability.record(.transient(
                phase: .ownership,
                errorCode: .authorizationUnavailable
            ))
        case .mismatch:
            recordOwnerMismatch()
        }
        // loginFromCache installs the token on the shared Convex client before
        // returning it, so an unvalidated result must fail closed.
        await rejectInstalledAuthentication()
        return nil
    }

    private func validateOwnerTokenIdentifier(_ ownerTokenIdentifier: String) -> OwnerValidation {
        guard let expectedOwnerTokenIdentifier = expectedOwnerTokenIdentifier() else {
            return .unavailable
        }
        return ownerTokenIdentifier == expectedOwnerTokenIdentifier ? .current : .mismatch
    }

    private func rejectInstalledAuthentication() async {
        await authenticationClient.logout()
    }

    private func recordOwnerMismatch() {
        syncScheduler.observability.record(.durableFailure(DurableSyncFailure(
            phase: .ownership,
            category: .ownership,
            errorCode: .ownerMismatch
        )))
    }
}

private func ciLabTouch() -> Int { 1 }
