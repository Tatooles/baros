import Foundation

/// Keeps Apple Health in step with committed Baros workouts (ADR 0005).
///
/// It reads snapshots, compares them with the ledger, and drives the recorder. It never writes Baros
/// records, and nothing in Baros waits on it, so a HealthKit failure can't change or block a workout.
@MainActor
public final class AppleHealthWorkoutReconciler {
    private let recorder: any AppleHealthWorkoutRecording
    private let watchLink: (any AppleHealthWatchLinking)?
    private let ledger: AppleHealthLedgerStore
    private let snapshotSource: any AppleHealthWorkoutSnapshotSource
    private let isSettingEnabled: () -> Bool
    private let now: () -> Date
    private let outcomeReporter: (any AppleHealthOutcomeReporting)?

    private var isPaused = false
    /// Bumped on every local-data reset, so a pass that started before the reset can't write the ledger.
    private var generation = 0
    private var isReconciliationPending = false
    /// Reattaching a session kept across a relaunch. No pass runs until it's done.
    private var recovery: Task<Void, Never>?
    /// Ledger entries a local-data reset gives back if it rolls back.
    private var entriesKeptIfResetFails: [AppleHealthLedgerEntry] = []
    private var drainTask: Task<Void, Never>?
    /// A Watch launch in flight. Passes keep running while it waits, so a slow Watch doesn't hold up other
    /// Health work; its result comes back as an event that the next pass handles.
    private var watchLaunch: WatchLaunch?
    /// The result of `watchLaunch`, waiting for the next pass.
    private var watchLaunchResult: AppleHealthWatchLaunchResult?
    /// Waits for the current launch and the pass that handles it. Tests wait on it.
    private(set) var watchLaunchTask: Task<Void, Never>?
    private var expiryTasks: [UUID: Task<Void, Never>] = [:]

    public init(
        recorder: any AppleHealthWorkoutRecording,
        ledger: AppleHealthLedgerStore,
        snapshotSource: any AppleHealthWorkoutSnapshotSource,
        watchLink: (any AppleHealthWatchLinking)? = nil,
        isSettingEnabled: @escaping () -> Bool,
        now: @escaping () -> Date = Date.init,
        outcomeReporter: (any AppleHealthOutcomeReporting)? = nil
    ) {
        self.recorder = recorder
        self.watchLink = watchLink
        self.ledger = ledger
        self.snapshotSource = snapshotSource
        self.isSettingEnabled = isSettingEnabled
        self.now = now
        self.outcomeReporter = outcomeReporter
    }

    /// Asks for a pass. Requests made while a pass runs are coalesced into one more pass.
    @discardableResult
    public func requestReconciliation() -> Task<Void, Never> {
        isReconciliationPending = true
        cancelLaunchIfWorkoutEnded()
        if let recovery { return recovery }
        if let drainTask { return drainTask }
        let task = Task { [weak self] in
            guard let self else { return }
            await drain()
        }
        drainTask = task
        return task
    }

    /// Reattaches a session HealthKit kept alive across a relaunch before any pass runs: a pass would
    /// mistake it for a lost one. Call it at launch, before anything can ask for a pass. Passes asked for
    /// meanwhile run once it's done.
    public func recoverActiveSession() {
        recovery = Task { [weak self, recorder] in
            await recorder.recoverActiveSession()
            guard let self else { return }
            recovery = nil
            if isReconciliationPending { await requestReconciliation().value }
        }
    }

    /// Called by local-data reset before it deletes rows. It never throws or waits: it stops further
    /// passes, discards live sessions, and clears the ledger. Saved Health copies stay (ADR 0005).
    public func prepareForLocalDataReset() {
        isPaused = true
        generation += 1
        // The launch's workout is about to go: tell its Watch session, if any, to end.
        if watchLaunch != nil { watchLink?.cancelLaunch() }
        for id in recorder.liveSessionWorkoutIDs() {
            recorder.discardSession(workoutID: id)
        }
        // A Watch writer can't be ended from here: tell it to discard before its ledger entry goes.
        // WatchConnectivity keeps the command queued until the Watch receives it.
        for entry in ledger.entries.values where !entry.isTerminal && entry.phase != .saved {
            guard case let .pairedDevice(token)? = entry.writer else { continue }
            watchLink?.send(.discard(workoutID: entry.workoutID, token: token))
        }
        // Kept until the reset ends: if it rolls back, the workouts stay, and so must their links to Health
        // copies, or later edits and deletes stop reaching Health. Live sessions were discarded above.
        entriesKeptIfResetFails = ledger.entries.values.filter { $0.isTerminal || $0.phase == .saved }
        ledger.removeAll()
    }

    /// Called after local-data reset finishes. A reset that rolled back gets back the entries for saved
    /// and settled workouts.
    public func resumeAfterLocalDataReset(succeeded: Bool) {
        if !succeeded {
            for entry in entriesKeptIfResetFails where ledger.entry(for: entry.workoutID) == nil {
                ledger.save(entry)
            }
        }
        entriesKeptIfResetFails = []
        isPaused = false
        requestReconciliation()
    }

    /// A workout finished or discarded during its Watch launch would otherwise leave the Watch waiting for
    /// the whole launch timeout. Stop the wait now.
    private func cancelLaunchIfWorkoutEnded() {
        guard let watchLaunch, watchLaunchResult == nil else { return }
        guard !isStillActive(watchLaunch.workoutID) else { return }
        watchLink?.cancelLaunch()
    }

    private func isStillActive(_ workoutID: UUID) -> Bool {
        guard let snapshots = try? snapshotSource.snapshots(includingWorkoutIDs: [workoutID]) else {
            return true // Unknown isn't "ended": record it as before.
        }
        guard let snapshot = snapshots.first(where: { $0.workoutID == workoutID }) else { return false }
        return !snapshot.isDeleted && snapshot.status == .active
    }

    private func drain() async {
        while isReconciliationPending {
            isReconciliationPending = false
            await runPass()
        }
        drainTask = nil
    }

    private func runPass() async {
        guard !isPaused else { return }
        if let launch = watchLaunch, let result = watchLaunchResult {
            watchLaunch = nil
            watchLaunchResult = nil
            await finishWatchLaunch(launch, result)
        }
        let passGeneration = generation
        let liveIDs = recorder.liveSessionWorkoutIDs()
        let trackedIDs = Set(ledger.entries.keys).union(liveIDs)

        let snapshots: [AppleHealthWorkoutSnapshot]
        do {
            snapshots = try snapshotSource.snapshots(includingWorkoutIDs: trackedIDs)
        } catch {
            // Unknown state isn't "missing": leave every session and entry as it is.
            return
        }
        let snapshotsByID = Dictionary(snapshots.map { ($0.workoutID, $0) }, uniquingKeysWith: { first, _ in first })
        let environment = AppleHealthEnvironment(
            isSettingEnabled: isSettingEnabled(),
            authorization: recorder.authorization(),
            now: now(),
            isWatchAvailable: watchLink?.isWatchAvailable ?? false
        )

        // A session recovered after a relaunch lost its age-limit timer: arm it for the time left.
        for workoutID in liveIDs where expiryTasks[workoutID] == nil {
            guard let startedAt = ledger.entry(for: workoutID)?.session?.startedAt else { continue }
            let elapsed = environment.now.timeIntervalSince(startedAt)
            scheduleExpiryPass(for: workoutID, after: max(0, AppleHealthEnvironment.maximumSessionAge - elapsed))
        }

        for workoutID in trackedIDs.union(snapshotsByID.keys).sorted(by: { $0.uuidString < $1.uuidString }) {
            guard isCurrent(passGeneration) else { return }
            let decision = AppleHealthWorkoutPolicy.decide(
                workoutID: workoutID,
                snapshot: snapshotsByID[workoutID],
                entry: ledger.entry(for: workoutID),
                hasLiveSession: liveIDs.contains(workoutID),
                isWatchLaunchPending: watchLaunch?.workoutID == workoutID,
                environment: environment
            )
            if let entry = decision.entry {
                let previous = ledger.entry(for: workoutID)
                ledger.save(entry)
                // Only a workout Health recording was tried for: every workout is observed, so one finished
                // with the setting off from the start would otherwise report too.
                let wasAttempted = previous.map { $0.writer != nil || $0.session != nil } ?? false
                if entry.phase == .abandoned, previous?.phase != .abandoned, wasAttempted {
                    // The policy abandons only for a removed workout or for writing turned off.
                    let snapshot = snapshotsByID[workoutID]
                    let isRemoved = snapshot.map { $0.isDeleted || $0.status == .discarded } ?? true
                    outcomeReporter?.record(.abandoned(isRemoved ? .workoutRemoved : .writingOff))
                }
            }
            guard let action = decision.action else { continue }
            await perform(action, snapshot: snapshotsByID[workoutID], passGeneration: passGeneration)
        }
    }

    private func perform(
        _ action: AppleHealthWorkoutAction,
        snapshot: AppleHealthWorkoutSnapshot?,
        passGeneration: Int
    ) async {
        switch action {
        case let .launchWatch(workoutID, startedAt, syncVersion):
            guard case .launchingPairedDevice? = ledger.entry(for: workoutID)?.state, watchLaunch == nil else { return }
            let launch = WatchLaunch(workoutID: workoutID, startedAt: startedAt, syncVersion: syncVersion, generation: passGeneration)
            watchLaunch = launch
            guard let watchLink else {
                watchLaunchResult = .failed(.launchFailed)
                requestReconciliation()
                return
            }
            // Not awaited here: the result comes back as an event, and the pass moves on.
            watchLaunchTask = Task { [weak self, watchLink] in
                let result = await watchLink.prepareWatchSession(workoutID: workoutID)
                guard let self, watchLaunch == launch else { return }
                watchLaunchResult = result
                await requestReconciliation().value
            }

        case let .sendWatchCommand(command):
            watchLink?.send(command)

        case let .startSession(workoutID, startedAt, syncVersion):
            do {
                try await recorder.startSession(workoutID: workoutID, startedAt: startedAt, syncVersion: syncVersion)
                scheduleExpiryPass(for: workoutID, after: AppleHealthEnvironment.maximumSessionAge)
            } catch {
                update(workoutID, passGeneration, reporting: error == .terminal ? .abandoned(.healthKitRefused) : nil) { entry in
                    entry.state = error == .terminal ? .abandoned(nil) : .sessionLost(entry.session)
                }
            }

        case let .finishSession(workoutID, endedAt):
            do {
                let confirmation = try await recorder.finishSession(workoutID: workoutID, endedAt: endedAt)
                let saved = AppleHealthOutcome.saved(by: .iPhone, method: .liveSession, isConfirmed: confirmation == .visible)
                update(workoutID, passGeneration, reporting: saved) { entry in
                    entry.state = .saved(AppleHealthLedgerEntry.HealthCopy(
                        writer: .thisDevice,
                        syncVersion: entry.lastWrittenVersion,
                        startedAt: snapshot?.startedAt,
                        endedAt: endedAt,
                        isSaveConfirmed: confirmation == .visible
                    ))
                }
            } catch {
                update(workoutID, passGeneration, reporting: error == .terminal ? .abandoned(.healthKitRefused) : nil) { entry in
                    // After a transient failure the session has ended. The next pass checks Health, then
                    // saves with the fallback.
                    entry.state = error == .terminal ? .abandoned(nil) : .sessionLost(entry.session)
                }
            }

        case let .replaceSavedWorkout(workoutID, startedAt, endedAt, syncVersion):
            guard let copy = ledger.entry(for: workoutID)?.copy else { return }
            do {
                let existing = try await recorder.savedWorkout(workoutID: workoutID)
                guard isCurrent(passGeneration), isSettingEnabled() else { return }
                guard let existing else {
                    // After a confirmed save, a missing copy means the person deleted it in Health.
                    // Otherwise (saved while locked) it may not be readable yet: retry later.
                    if copy.isSaveConfirmed {
                        update(workoutID, passGeneration) { $0.state = .removedInHealth(copy.writer) }
                    }
                    return
                }
                if existing.startedAt == startedAt, existing.endedAt == endedAt {
                    // The replacement already landed (for example, before a crash): adopt it.
                    updateSavedCopy(workoutID, passGeneration) { saved in
                        saved.isSaveConfirmed = true
                        saved.syncVersion = existing.syncVersion ?? saved.syncVersion
                        saved.startedAt = startedAt
                        saved.endedAt = endedAt
                    }
                    return
                }
                let version = max(syncVersion, (existing.syncVersion ?? 0) + 1)
                let confirmation = try await recorder.saveWorkout(
                    workoutID: workoutID,
                    startedAt: startedAt,
                    endedAt: endedAt,
                    syncVersion: version
                )
                updateSavedCopy(workoutID, passGeneration) { saved in
                    saved.isSaveConfirmed = confirmation == .visible
                    saved.syncVersion = version
                    saved.startedAt = startedAt
                    saved.endedAt = endedAt
                }
            } catch {
                guard error == .terminal else { return } // Retried on the next pass.
                update(workoutID, passGeneration, reporting: .abandoned(.healthKitRefused)) { $0.state = .abandoned(copy.writer) }
            }

        case let .deleteSavedWorkout(workoutID):
            guard let entry = ledger.entry(for: workoutID), let copy = entry.copy else { return }
            let isFirstAttempt = entry.phase == .saved
            do {
                if isFirstAttempt {
                    // Confirm the copy exists before deleting, and record the pending delete, so a delete
                    // interrupted by a crash is never mistaken for one the person made in Health.
                    let existing = try await recorder.savedWorkout(workoutID: workoutID)
                    guard isCurrent(passGeneration) else { return }
                    guard existing != nil else {
                        // Already gone: the person deleted it in Health first. Never bring it back.
                        // A copy saved while locked may not be readable yet: retry on a later pass.
                        if copy.isSaveConfirmed {
                            update(workoutID, passGeneration) { $0.state = .removedInHealth(copy.writer) }
                        }
                        return
                    }
                    update(workoutID, passGeneration) { $0.state = .deletingWithWorkout(copy) }
                }
                let deletedCount = try await recorder.deleteSavedWorkout(workoutID: workoutID)
                // Zero on the first attempt: the person deleted it in Health after the lookup. Zero when
                // resuming a recorded delete: Baros deleted it before a crash.
                let isRemovedInHealth = deletedCount == 0 && isFirstAttempt
                update(workoutID, passGeneration) { entry in
                    entry.state = isRemovedInHealth ? .removedInHealth(copy.writer) : .deletedWithWorkout(copy)
                }
            } catch {
                if error == .terminal {
                    update(workoutID, passGeneration, reporting: .abandoned(.healthKitRefused)) { $0.state = .abandoned(copy.writer) }
                } else if isFirstAttempt {
                    // HealthKit answered: this first delete didn't happen. Look the copy up again next time.
                    update(workoutID, passGeneration) { $0.state = .saved(copy) }
                }
                // Resuming an interrupted delete: an earlier attempt may have succeeded, so keep the record.
            }

        case let .discardSession(workoutID):
            recorder.discardSession(workoutID: workoutID)

        case let .saveWorkout(workoutID, startedAt, endedAt, syncVersion):
            // The fallback saves this device's copy. A restore saves a deleted copy again, under its writer.
            guard let entry = ledger.entry(for: workoutID), let writer = entry.writer else { return }
            let isRestoring = entry.phase == .deletingWithWorkout || entry.phase == .deletedWithWorkout
            // This device saves a fallback or a restore; a copy found in Health is credited to its writer.
            let existingWriter: AppleHealthOutcome.Writer = writer == .thisDevice ? .iPhone : .watch
            do {
                if let existing = try await recorder.savedWorkout(workoutID: workoutID) {
                    let adopted = AppleHealthOutcome.saved(by: existingWriter, method: isRestoring ? .restored : .existingCopy, isConfirmed: true)
                    update(workoutID, passGeneration, reporting: adopted) {
                        $0.state = .saved(AppleHealthLedgerEntry.HealthCopy(
                            writer: writer,
                            syncVersion: existing.syncVersion ?? entry.lastWrittenVersion,
                            startedAt: existing.startedAt,
                            endedAt: existing.endedAt,
                            isSaveConfirmed: true
                        ))
                    }
                    if isRestoring, existing.startedAt != startedAt || existing.endedAt != endedAt {
                        // A restore found a surviving copy with other times: replace it on the next pass.
                        requestReconciliation()
                    }
                    return
                }
                // The lookup can wait; the setting, permission, or a reset may have changed meanwhile.
                guard isCurrent(passGeneration) else { return }
                guard isSettingEnabled(), recorder.authorization() == .authorized else {
                    // Finished while writing was off: never written, as in the policy.
                    update(workoutID, passGeneration, reporting: .abandoned(.writingOff)) { $0.state = .abandoned(nil) }
                    return
                }
                let confirmation = try await recorder.saveWorkout(
                    workoutID: workoutID,
                    startedAt: startedAt,
                    endedAt: endedAt,
                    syncVersion: syncVersion
                )
                let saved = AppleHealthOutcome.saved(
                    by: .iPhone,
                    method: isRestoring ? .restored : .fallback,
                    isConfirmed: confirmation == .visible
                )
                update(workoutID, passGeneration, reporting: saved) {
                    $0.state = .saved(AppleHealthLedgerEntry.HealthCopy(
                        writer: writer,
                        syncVersion: syncVersion,
                        startedAt: startedAt,
                        endedAt: endedAt,
                        isSaveConfirmed: confirmation == .visible
                    ))
                }
            } catch {
                guard error == .terminal else { return } // Retried on the next pass.
                update(workoutID, passGeneration, reporting: .abandoned(.healthKitRefused)) { $0.state = .abandoned(nil) }
            }
        }
    }

    /// Acts on a Watch launch's result, at the start of a pass, so nothing else touches the workout meanwhile.
    private func finishWatchLaunch(_ launch: WatchLaunch, _ result: AppleHealthWatchLaunchResult) async {
        let workoutID = launch.workoutID
        let passGeneration = launch.generation
        guard isCurrent(passGeneration), case let .launchingPairedDevice(session)? = ledger.entry(for: workoutID)?.state
        else { return }
        let isReady = result == .ready
        if case let .failed(failure) = result {
            outcomeReporter?.record(.watchLaunchFellBack(isStillActive(workoutID) ? failure : .workoutEnded))
        }
        if !isReady, !isStillActive(workoutID) {
            // Finished or discarded during the launch: start no session. The pass that follows saves a
            // finished workout with the fallback and abandons a discarded one.
            update(workoutID, passGeneration) { $0.state = .sessionLost(session) }
            return
        }
        guard isReady, let watchLink else {
            // A definite or timed-out failure before any claim: the iPhone records it instead.
            update(workoutID, passGeneration) { $0.state = .recording(session) }
            await perform(
                .startSession(workoutID: workoutID, startedAt: launch.startedAt, syncVersion: launch.syncVersion),
                snapshot: nil,
                passGeneration: passGeneration
            )
            return
        }
        // Record the Watch as the writer before the claim leaves, so the iPhone can never also save it.
        let token = UUID()
        update(workoutID, passGeneration) { $0.state = .pairedDeviceRecording(token: token, session) }
        await watchLink.sendClaim(
            workoutID: workoutID, startedAt: launch.startedAt, token: token, syncVersion: launch.syncVersion
        )
    }

    /// The Watch carried out a command. Only an acknowledgement for the pending command counts.
    public func handleWatchAcknowledgement(workoutID: UUID, token: UUID, outcome: AppleHealthWatchOutcome) {
        // Only a live claim's acknowledgement counts. One for an old claim, or a late duplicate after the copy
        // was saved, is ignored: abandoning a saved copy would stop later edits and deletes reaching it.
        guard !isPaused, var entry = ledger.entry(for: workoutID), entry.liveClaimToken == token else { return }
        let reported: AppleHealthOutcome
        switch outcome {
        case .saved, .savedWhileLocked:
            guard case let .awaitingPairedDevice(_, .finish(startedAt, endedAt, syncVersion)) = entry.state else { return }
            // Saved on the Watch, but the copy reaches this iPhone's Health store only through Health's own
            // sync. Until the iPhone has read it, a missing copy means "not here yet", not "deleted in Health".
            entry.state = .saved(AppleHealthLedgerEntry.HealthCopy(
                writer: .pairedDevice(token: token),
                syncVersion: syncVersion,
                startedAt: startedAt,
                endedAt: endedAt,
                isSaveConfirmed: false
            ))
            reported = .saved(by: .watch, method: .liveSession, isConfirmed: outcome == .saved)
        case .discarded:
            entry.state = .abandoned(.pairedDevice(token: token))
            reported = .watchAcknowledgementDiscarded
        case .failed:
            entry.state = .abandoned(.pairedDevice(token: token))
            reported = .watchAcknowledgementFailed
        }
        ledger.save(entry)
        outcomeReporter?.record(reported)
        // An edit or delete made while the Watch was saving waited for this: apply it to the copy now.
        requestReconciliation()
    }

    /// What the Watch should do with its session, when it asks (after a relaunch, or from its End button).
    /// `nil` means keep recording. A workout the iPhone doesn't know is discarded.
    public func watchCommand(forStatusOf workoutID: UUID, token: UUID, isEndRequest: Bool) -> AppleHealthWatchCommand? {
        guard var entry = ledger.entry(for: workoutID), entry.liveClaimToken == token else {
            // A claim the iPhone doesn't know or has given up on: its session can never be saved.
            return .discard(workoutID: workoutID, token: token)
        }
        if case let .awaitingPairedDevice(_, pending) = entry.state {
            return pending.watchCommand(workoutID: workoutID, token: token)
        }
        let isActive = (try? snapshotSource.snapshots(includingWorkoutIDs: [workoutID]))?
            .first { $0.workoutID == workoutID }?.status == .active
        guard isEndRequest || !isActive else { return nil }
        guard isActive else {
            // Not active any more: the next pass decides finish or discard.
            requestReconciliation()
            return nil
        }
        // Ended on the Watch while the Baros workout continues: this workout gets no Health copy.
        entry.state = .awaitingPairedDevice(token: token, .discard)
        ledger.save(entry)
        return .discard(workoutID: workoutID, token: token)
    }

    /// One pass just after the new session reaches its age limit, even if nothing else changes.
    private func scheduleExpiryPass(for workoutID: UUID, after delay: TimeInterval) {
        expiryTasks[workoutID]?.cancel()
        expiryTasks[workoutID] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay + 1))
            guard !Task.isCancelled, let self else { return }
            expiryTasks[workoutID] = nil
            guard recorder.liveSessionWorkoutIDs().contains(workoutID) else { return }
            requestReconciliation()
        }
    }

    /// Applies `change` while the pass is current. `outcome` is reported only if the entry reached a new
    /// phase, so each workout reports a final outcome once.
    private func update(
        _ workoutID: UUID,
        _ passGeneration: Int,
        reporting outcome: AppleHealthOutcome? = nil,
        _ change: (inout AppleHealthLedgerEntry) -> Void
    ) {
        guard isCurrent(passGeneration), var entry = ledger.entry(for: workoutID) else { return }
        let previousPhase = entry.phase
        change(&entry)
        ledger.save(entry)
        if let outcome, entry.phase != previousPhase {
            outcomeReporter?.record(outcome)
        }
    }

    /// Edits the saved copy's record only while the entry is still saved: it may have changed during the
    /// HealthKit call.
    private func updateSavedCopy(
        _ workoutID: UUID,
        _ passGeneration: Int,
        _ change: (inout AppleHealthLedgerEntry.HealthCopy) -> Void
    ) {
        update(workoutID, passGeneration) { entry in
            guard case var .saved(copy) = entry.state else { return }
            change(&copy)
            entry.state = .saved(copy)
        }
    }

    private func isCurrent(_ passGeneration: Int) -> Bool {
        !isPaused && generation == passGeneration
    }
}

private struct WatchLaunch: Equatable {
    let workoutID: UUID
    let startedAt: Date
    let syncVersion: Int64
    let generation: Int
}

extension AppleHealthWorkoutReconciler: LocalDataResetObserving {
    public func localDataResetWillBegin() {
        prepareForLocalDataReset()
    }

    public func localDataResetDidEnd(succeeded: Bool) {
        resumeAfterLocalDataReset(succeeded: succeeded)
    }
}
