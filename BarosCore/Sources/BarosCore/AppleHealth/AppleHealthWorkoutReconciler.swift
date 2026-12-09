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
    /// The device this reconciler runs on, for outcome reports. The ledger's roles are relative to it.
    private let thisDevice: AppleHealthOutcome.Writer
    private let sleep: @MainActor (Duration) async -> Void

    private var isPaused = false
    /// Bumped on every local-data reset, so a pass that started before the reset can't write the ledger.
    private var generation = 0
    private var isReconciliationPending = false
    /// Reattaching a session kept across a relaunch. No pass runs until it's done.
    private var recovery: Task<Void, Never>?
    /// Ledger entries a local-data reset gives back if it rolls back.
    private var entriesKeptIfResetFails: [AppleHealthLedgerEntry] = []
    private var drainTask: Task<Void, Never>?
    /// The workout whose Watch launch the current pass is waiting on.
    private var launchingWorkoutID: UUID?
    private var expiryTasks: [UUID: Task<Void, Never>] = [:]
    /// A pass after a transient HealthKit failure, so the save isn't left waiting for the next app event.
    private var retryTask: Task<Void, Never>?
    /// Retries since the last pass without a transient failure. Each one waits twice as long, up to a cap.
    private var consecutiveRetries = 0
    private var hadTransientFailureThisPass = false

    /// The first retry's delay. A locked phone's Health data stays unreadable until it's unlocked.
    static let retryDelay: Duration = .seconds(30)
    /// How long launch waits for HealthKit to hand back a session kept across a relaunch.
    static let recoveryTimeout: Duration = .seconds(10)

    public init(
        recorder: any AppleHealthWorkoutRecording,
        ledger: AppleHealthLedgerStore,
        snapshotSource: any AppleHealthWorkoutSnapshotSource,
        watchLink: (any AppleHealthWatchLinking)? = nil,
        isSettingEnabled: @escaping () -> Bool,
        now: @escaping () -> Date = Date.init,
        outcomeReporter: (any AppleHealthOutcomeReporting)? = nil,
        thisDevice: AppleHealthOutcome.Writer = .iPhone,
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.recorder = recorder
        self.watchLink = watchLink
        self.ledger = ledger
        self.snapshotSource = snapshotSource
        self.isSettingEnabled = isSettingEnabled
        self.now = now
        self.outcomeReporter = outcomeReporter
        self.thisDevice = thisDevice
        self.sleep = sleep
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
    /// meanwhile run once it's done, or once HealthKit has kept them waiting `recoveryTimeout`.
    public func recoverActiveSession() {
        let attempt = Task { [recorder] in await recorder.recoverActiveSession() }
        recovery = Task { [weak self, sleep] in
            let isRecovered = await Self.firstToFinish(attempt, orAfter: Self.recoveryTimeout, sleep: sleep)
            guard let self else { return }
            recovery = nil
            if !isRecovered {
                // Passes go ahead without the session. If it comes back later, a pass adopts it, or discards
                // it if the fallback saved the workout meanwhile, so there's still one copy.
                Task { [weak self] in
                    await attempt.value
                    self?.requestReconciliation()
                }
            }
            if isReconciliationPending { await requestReconciliation().value }
        }
    }

    /// Whether `task` finished before `timeout`. It isn't cancelled: HealthKit's call can't be.
    private static func firstToFinish(
        _ task: Task<Void, Never>,
        orAfter timeout: Duration,
        sleep: @escaping @MainActor (Duration) async -> Void
    ) async -> Bool {
        let race = Race()
        return await withCheckedContinuation { continuation in
            race.continuation = continuation
            let timer = Task {
                await sleep(timeout)
                race.finish(false)
            }
            Task {
                await task.value
                timer.cancel()
                race.finish(true)
            }
        }
    }

    @MainActor
    private final class Race {
        var continuation: CheckedContinuation<Bool, Never>?

        func finish(_ result: Bool) {
            continuation?.resume(returning: result)
            continuation = nil
        }
    }

    /// Called by local-data reset before it deletes rows. It never throws or waits: it stops further
    /// passes, discards live sessions, and clears the ledger. Saved Health copies stay (ADR 0005).
    public func prepareForLocalDataReset() {
        isPaused = true
        generation += 1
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

    /// A pass waiting on a Watch launch can't see changes until the wait ends, so a workout finished or
    /// discarded meanwhile would leave the Watch running for the whole launch timeout. Stop the wait now.
    private func cancelLaunchIfWorkoutEnded() {
        guard let launchingWorkoutID else { return }
        guard let snapshot = try? snapshotSource.snapshots(includingWorkoutIDs: [launchingWorkoutID])
            .first(where: { $0.workoutID == launchingWorkoutID }) else { return }
        if snapshot.isDeleted || snapshot.status != .active {
            watchLink?.cancelLaunch()
        }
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
        hadTransientFailureThisPass = false
        defer {
            if !hadTransientFailureThisPass {
                // Nothing is left to retry, so a later failure starts again from the first delay.
                consecutiveRetries = 0
                retryTask?.cancel()
                retryTask = nil
            }
        }

        // A session recovered after a relaunch lost its age-limit timer: arm it for the time left.
        let passStart = now()
        for workoutID in liveIDs where expiryTasks[workoutID] == nil {
            guard let startedAt = ledger.entry(for: workoutID)?.session?.startedAt else { continue }
            let elapsed = passStart.timeIntervalSince(startedAt)
            scheduleExpiryPass(for: workoutID, after: max(0, AppleHealthEnvironment.maximumSessionAge - elapsed))
        }

        for workoutID in trackedIDs.union(snapshotsByID.keys).sorted(by: { $0.uuidString < $1.uuidString }) {
            guard isCurrent(passGeneration) else { return }
            if isSettled(workoutID, snapshot: snapshotsByID[workoutID]) {
                ledger.remove(workoutID)
                continue
            }
            // Read for each workout: an earlier workout's HealthKit call can take seconds, and the setting or
            // permission may change meanwhile.
            let decision = AppleHealthWorkoutPolicy.decide(
                workoutID: workoutID,
                snapshot: snapshotsByID[workoutID],
                entry: ledger.entry(for: workoutID),
                hasLiveSession: recorder.liveSessionWorkoutIDs().contains(workoutID),
                environment: currentEnvironment()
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

    /// A terminal entry matters only while its workout is active: it stops a later pass from recording it.
    /// Once the workout has finished, been discarded or deleted, or is gone, a pass leaves that workout
    /// alone without an entry too, so the entry is dropped rather than kept forever.
    private func isSettled(_ workoutID: UUID, snapshot: AppleHealthWorkoutSnapshot?) -> Bool {
        guard ledger.entry(for: workoutID)?.isTerminal == true,
              !recorder.liveSessionWorkoutIDs().contains(workoutID) else { return false }
        guard let snapshot else { return true }
        return snapshot.isDeleted || snapshot.status != .active
    }

    private func currentEnvironment() -> AppleHealthEnvironment {
        AppleHealthEnvironment(
            isSettingEnabled: isSettingEnabled(),
            authorization: recorder.authorization(),
            now: now(),
            isWatchAvailable: watchLink?.isWatchAvailable ?? false
        )
    }

    private func perform(
        _ action: AppleHealthWorkoutAction,
        snapshot: AppleHealthWorkoutSnapshot?,
        passGeneration: Int
    ) async {
        switch action {
        case let .launchWatch(workoutID, startedAt, syncVersion):
            guard case let .launchingPairedDevice(session)? = ledger.entry(for: workoutID)?.state else { return }
            launchingWorkoutID = workoutID
            let launch = await watchLink?.prepareWatchSession(workoutID: workoutID) ?? .failed(.launchFailed)
            let isReady = launch == .ready
            launchingWorkoutID = nil
            guard isCurrent(passGeneration) else { return }
            if case let .failed(failure) = launch {
                outcomeReporter?.record(.watchLaunchFellBack(isStillActive(workoutID) ? failure : .workoutEnded))
            }
            if !isReady, !isStillActive(workoutID) {
                // Finished or discarded during the launch: start no session. The next pass saves a finished
                // workout with the fallback and abandons a discarded one.
                update(workoutID, passGeneration) { $0.state = .sessionLost(session) }
                return
            }
            guard isReady, let watchLink else {
                // A definite or timed-out failure before any claim: the iPhone records it instead.
                update(workoutID, passGeneration) { $0.state = .recording(session) }
                await perform(.startSession(workoutID: workoutID, startedAt: startedAt, syncVersion: syncVersion),
                              snapshot: snapshot, passGeneration: passGeneration)
                return
            }
            // Record the Watch as the writer before the claim leaves, so the iPhone can never also save it.
            let token = UUID()
            update(workoutID, passGeneration) { $0.state = .pairedDeviceRecording(token: token, session) }
            await watchLink.sendClaim(workoutID: workoutID, startedAt: startedAt, token: token, syncVersion: syncVersion)

        case let .sendWatchCommand(command):
            watchLink?.send(command)

        case let .startSession(workoutID, startedAt, syncVersion):
            do {
                try await recorder.startSession(workoutID: workoutID, startedAt: startedAt, syncVersion: syncVersion)
                scheduleExpiryPass(for: workoutID, after: AppleHealthEnvironment.maximumSessionAge)
            } catch {
                update(workoutID, passGeneration, reporting: error == .terminal ? .abandoned(.healthKitRefused) : nil) { entry in
                    entry.state = error == .terminal ? .abandoned : .sessionLost(entry.session)
                }
            }

        case let .finishSession(workoutID, endedAt):
            do {
                let confirmation = try await recorder.finishSession(workoutID: workoutID, endedAt: endedAt)
                let saved = AppleHealthOutcome.saved(by: thisDevice, method: .liveSession, isConfirmed: confirmation == .visible)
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
                    // After a transient failure the session has ended. The retry pass checks Health, then
                    // saves with the fallback.
                    entry.state = error == .terminal ? .abandoned : .sessionLost(entry.session)
                }
                if error == .transient { scheduleRetryPass() }
            }

        case let .replaceSavedWorkout(workoutID, startedAt, endedAt, syncVersion):
            guard let copy = ledger.entry(for: workoutID)?.copy else { return }
            do {
                let existing = try await recorder.savedWorkout(workoutID: workoutID)
                guard isCurrent(passGeneration), isSettingEnabled(), recorder.authorization() == .authorized else { return }
                guard let existing else {
                    handleMissingCopy(workoutID, copy, passGeneration)
                    return
                }
                if existing.startedAt == startedAt, existing.endedAt == endedAt {
                    // The replacement already landed (for example, before a crash): adopt it.
                    updateSavedCopy(workoutID, passGeneration) { saved in
                        saved.isSaveConfirmed = true
                        saved.missingSince = nil
                        saved.syncVersion = existing.syncVersion ?? saved.syncVersion
                        saved.startedAt = startedAt
                        saved.endedAt = endedAt
                    }
                    return
                }
                // Deleted during the lookup: the next pass deletes the copy instead of replacing it first.
                guard isStillSavable(workoutID) else { return }
                let version = max(syncVersion, (existing.syncVersion ?? 0) + 1)
                let confirmation = try await recorder.saveWorkout(
                    workoutID: workoutID,
                    startedAt: startedAt,
                    endedAt: endedAt,
                    syncVersion: version
                )
                updateSavedCopy(workoutID, passGeneration) { saved in
                    saved.isSaveConfirmed = confirmation == .visible
                    saved.missingSince = nil
                    saved.syncVersion = version
                    saved.startedAt = startedAt
                    saved.endedAt = endedAt
                }
            } catch {
                guard error == .terminal else { return } // Retried on the next pass.
                update(workoutID, passGeneration, reporting: .abandoned(.healthKitRefused)) { $0.state = .abandoned }
            }

        case let .deleteSavedWorkout(workoutID):
            guard let entry = ledger.entry(for: workoutID), let copy = entry.copy else { return }
            let isFirstAttempt = entry.phase == .saved
            do {
                if isFirstAttempt {
                    // Confirm the copy exists before deleting, and record the pending delete, so a delete
                    // interrupted by a crash is never mistaken for one the person made in Health.
                    let existing = try await recorder.savedWorkout(workoutID: workoutID)
                    // Without access the delete fails as refused, which would forget the copy for good.
                    guard isCurrent(passGeneration), recorder.authorization() == .authorized else { return }
                    guard existing != nil else {
                        // Already gone: the person deleted it in Health first. Never bring it back.
                        handleMissingCopy(workoutID, copy, passGeneration)
                        return
                    }
                    update(workoutID, passGeneration) { $0.state = .deletingWithWorkout(copy) }
                }
                let deletedCount = try await recorder.deleteSavedWorkout(workoutID: workoutID)
                // Zero on the first attempt: the person deleted it in Health after the lookup. Zero when
                // resuming a recorded delete: Baros deleted it before a crash.
                let isRemovedInHealth = deletedCount == 0 && isFirstAttempt
                update(workoutID, passGeneration) { entry in
                    entry.state = isRemovedInHealth ? .removedInHealth : .deletedWithWorkout(copy)
                }
            } catch {
                if error == .terminal {
                    update(workoutID, passGeneration, reporting: .abandoned(.healthKitRefused)) { $0.state = .abandoned }
                } else if isFirstAttempt {
                    // HealthKit answered: this first delete didn't happen. Look the copy up again next time.
                    update(workoutID, passGeneration) { $0.state = .saved(copy) }
                }
                // Resuming an interrupted delete: an earlier attempt may have succeeded, so keep the record.
            }

        case let .discardSession(workoutID):
            recorder.discardSession(workoutID: workoutID)
            // A late session for a saved workout was ended first; apply any edit or delete it held up now.
            if ledger.entry(for: workoutID)?.copy != nil { requestReconciliation() }

        case let .saveWorkout(workoutID, startedAt, endedAt, syncVersion):
            // The fallback saves this device's copy. A restore saves a deleted copy again, under its writer.
            guard let entry = ledger.entry(for: workoutID), let writer = entry.writer else { return }
            let isRestoring = entry.phase == .deletingWithWorkout || entry.phase == .deletedWithWorkout
            // This device saves a fallback or a restore; a copy found in Health is credited to its writer.
            let existingWriter = outcomeWriter(for: writer)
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
                // The lookup can wait; the setting, permission, the workout, or a reset may have changed
                // meanwhile.
                guard isCurrent(passGeneration) else { return }
                guard isStillSavable(workoutID) else { return } // The next pass abandons or keeps it deleted.
                guard !recorder.liveSessionWorkoutIDs().contains(workoutID) else {
                    // HealthKit handed back a kept session meanwhile: the next pass finishes it, with the heart
                    // rate and energy it collected, instead of saving without them.
                    requestReconciliation()
                    return
                }
                guard isSettingEnabled(), recorder.authorization() == .authorized else {
                    // Finished while writing was off: never written, as in the policy.
                    update(workoutID, passGeneration, reporting: .abandoned(.writingOff)) { $0.state = .abandoned }
                    return
                }
                let confirmation = try await recorder.saveWorkout(
                    workoutID: workoutID,
                    startedAt: startedAt,
                    endedAt: endedAt,
                    syncVersion: syncVersion
                )
                let saved = AppleHealthOutcome.saved(
                    by: thisDevice,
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
                guard error == .terminal else {
                    scheduleRetryPass()
                    return
                }
                update(workoutID, passGeneration, reporting: .abandoned(.healthKitRefused)) { $0.state = .abandoned }
            }
        }
    }

    /// A lookup didn't find a saved copy. After a confirmed save, the person deleted it in Health. An
    /// unconfirmed copy may not be readable here yet, so it's looked for again on later passes, but only
    /// for `unconfirmedCopyWait`: one that never arrives must not be looked up forever.
    private func handleMissingCopy(
        _ workoutID: UUID,
        _ copy: AppleHealthLedgerEntry.HealthCopy,
        _ passGeneration: Int
    ) {
        let now = now()
        if copy.isSaveConfirmed {
            update(workoutID, passGeneration) { $0.state = .removedInHealth }
        } else if let missingSince = copy.missingSince {
            guard now.timeIntervalSince(missingSince) > AppleHealthLedgerEntry.HealthCopy.unconfirmedCopyWait else { return }
            update(workoutID, passGeneration) { $0.state = .removedInHealth }
        } else {
            updateSavedCopy(workoutID, passGeneration) { $0.missingSince = now }
        }
    }

    /// Whether the workout is still a finished, undeleted workout. Unknown counts as no: a retry pass
    /// decides from a fresh read.
    private func isStillSavable(_ workoutID: UUID) -> Bool {
        guard let snapshots = try? snapshotSource.snapshots(includingWorkoutIDs: [workoutID]) else {
            scheduleRetryPass()
            return false
        }
        guard let snapshot = snapshots.first(where: { $0.workoutID == workoutID }) else { return false }
        return !snapshot.isDeleted && snapshot.status == .completed
    }

    /// One pass after a transient failure, waiting longer after each consecutive one. Passes are
    /// idempotent, so a retry that finds nothing to do changes nothing.
    private func scheduleRetryPass() {
        hadTransientFailureThisPass = true
        guard retryTask == nil else { return }
        let delay = Self.retryDelay * (1 << min(consecutiveRetries, 5))
        consecutiveRetries += 1
        retryTask = Task { [weak self, sleep] in
            await sleep(delay)
            guard !Task.isCancelled, let self else { return }
            retryTask = nil
            requestReconciliation()
        }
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
            reported = .saved(by: outcomeWriter(for: .pairedDevice(token: token)), method: .liveSession, isConfirmed: outcome == .saved)
        case .discarded:
            entry.state = .abandoned
            reported = .watchAcknowledgementDiscarded
        case .failed:
            entry.state = .abandoned
            reported = .watchAcknowledgementFailed
        }
        ledger.save(entry)
        outcomeReporter?.record(reported)
        // An edit or delete made while the Watch was saving waited for this: apply it to the copy now.
        requestReconciliation()
    }

    /// What deleting this workout from Baros does to its Health copy. Only a copy this device knows is
    /// saved counts, whichever device recorded it: Baros deletes either from here (ADR 0005).
    public func copyDeletion(for workoutID: UUID) -> AppleHealthCopyDeletion {
        guard ledger.entry(for: workoutID)?.phase == .saved else { return .noCopy }
        return recorder.authorization() == .authorized ? .deletesCopy : .keepsCopyWithoutAccess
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

    private func outcomeWriter(for writer: AppleHealthLedgerEntry.Writer) -> AppleHealthOutcome.Writer {
        switch writer {
        case .thisDevice: thisDevice
        case .pairedDevice: thisDevice == .iPhone ? .watch : .iPhone
        }
    }

    private func isCurrent(_ passGeneration: Int) -> Bool {
        !isPaused && generation == passGeneration
    }
}

extension AppleHealthWorkoutReconciler: LocalDataResetObserving {
    public func localDataResetWillBegin() {
        prepareForLocalDataReset()
    }

    public func localDataResetDidEnd(succeeded: Bool) {
        resumeAfterLocalDataReset(succeeded: succeeded)
    }
}
