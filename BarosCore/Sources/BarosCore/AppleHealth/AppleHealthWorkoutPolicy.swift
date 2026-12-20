import Foundation

public enum AppleHealthWorkoutAction: Equatable, Sendable {
    case startSession(workoutID: UUID, startedAt: Date, syncVersion: Int64)
    case finishSession(workoutID: UUID, endedAt: Date)
    case discardSession(workoutID: UUID)
    /// Offline save of a workout without a surviving live session (ADR 0005, "Fallback write").
    case saveWorkout(workoutID: UUID, startedAt: Date, endedAt: Date, syncVersion: Int64)
    /// Replace the saved Health copy after its date or duration changed (a higher sync version).
    case replaceSavedWorkout(workoutID: UUID, startedAt: Date, endedAt: Date, syncVersion: Int64)
    /// Delete the saved Health copy because the Baros workout was deleted.
    case deleteSavedWorkout(workoutID: UUID)
    /// Launch the Baros Watch app for this workout; on success the Watch becomes the writer.
    case launchWatch(workoutID: UUID, startedAt: Date, syncVersion: Int64)
    /// Send (or resend) the Watch writer's pending command.
    case sendWatchCommand(AppleHealthWatchCommand)
}

public struct AppleHealthWorkoutDecision: Equatable, Sendable {
    /// The entry to store before the action runs, so the writer is recorded before any save.
    /// `nil` means this device doesn't track the workout, and any entry it had is dropped.
    public let entry: AppleHealthLedgerEntry?
    public let action: AppleHealthWorkoutAction?
}

/// The level-triggered rules from ADR 0005.
///
/// Each pass compares a workout's committed state with its ledger entry and returns at most one
/// action. It never replays events, so the result depends only on the current state.
public enum AppleHealthWorkoutPolicy {
    public static func decide(
        workoutID: UUID,
        snapshot: AppleHealthWorkoutSnapshot?,
        entry existingEntry: AppleHealthLedgerEntry?,
        hasLiveSession: Bool,
        isWatchLaunchPending: Bool = false,
        environment: AppleHealthEnvironment
    ) -> AppleHealthWorkoutDecision {
        let discardLive: AppleHealthWorkoutAction? = hasLiveSession ? .discardSession(workoutID: workoutID) : nil

        let isNewlyObserved = existingEntry == nil
        guard let entry = existingEntry ?? observedEntry(for: snapshot) else {
            // Not started on this device, for example a workout that arrived by sync.
            return AppleHealthWorkoutDecision(entry: nil, action: discardLive)
        }

        switch entry.state {
        case .launchingPairedDevice where isWatchLaunchPending:
            // The launch's result decides the writer; until it comes back, nothing changes. A workout that
            // ended meanwhile has already cut the launch short.
            return AppleHealthWorkoutDecision(entry: entry, action: nil)
        case .removedInHealth, .abandoned:
            // A terminal entry matters only while its workout is active: it stops a later pass from recording
            // it. Once the workout has ended or is gone, a pass leaves it alone without one, so it's dropped.
            let isSettled = !hasLiveSession && (snapshot.map { $0.isDeleted || $0.status != .active } ?? true)
            return AppleHealthWorkoutDecision(entry: isSettled ? nil : entry, action: discardLive)
        case let .saved(copy), let .deletingWithWorkout(copy), let .deletedWithWorkout(copy):
            return decideSaved(snapshot, entry: entry, copy: copy, environment: environment, discardLive: discardLive)
        case let .pairedDeviceRecording(token, session):
            return decidePairedDevice(
                snapshot,
                entry: entry,
                token: token,
                session: session,
                environment: environment,
                discardLive: discardLive
            )
        case let .awaitingPairedDevice(token, pending):
            let command = pending.watchCommand(workoutID: entry.workoutID, token: token)
            return AppleHealthWorkoutDecision(entry: entry, action: .sendWatchCommand(command))
        case .observed, .launchingPairedDevice, .recording, .sessionLost:
            break
        }

        // A missing row (local-data reset, account deletion), a tombstone, or a discard: no Health copy.
        let abandoned = AppleHealthWorkoutDecision(
            entry: AppleHealthLedgerEntry(workoutID: entry.workoutID, state: .abandoned),
            action: discardLive
        )
        guard let snapshot, !snapshot.isDeleted else { return abandoned }

        switch snapshot.status {
        case .active:
            return decideActive(
                snapshot,
                entry: entry,
                isNewlyObserved: isNewlyObserved,
                hasLiveSession: hasLiveSession,
                environment: environment
            )
        case .completed:
            return decideCompleted(snapshot, entry: entry, hasLiveSession: hasLiveSession, environment: environment)
        case .discarded:
            return abandoned
        }
    }

    /// What a lookup that didn't find the saved copy means (ADR 0005, "Copy missing from Health"). `nil`
    /// means keep waiting for it.
    ///
    /// After a confirmed save, the person deleted it in Health. An unconfirmed copy may not be readable
    /// here yet, so it's looked for again on later passes, but only for `unconfirmedCopyWait`: one that
    /// never arrives must not be looked up forever.
    static func stateAfterMissingCopy(
        _ copy: AppleHealthLedgerEntry.HealthCopy,
        now: Date
    ) -> AppleHealthLedgerEntry.State? {
        if copy.isSaveConfirmed { return .removedInHealth }
        guard let missingSince = copy.missingSince else {
            var copy = copy
            copy.missingSince = now
            return .saved(copy)
        }
        let hasWaited = now.timeIntervalSince(missingSince) > AppleHealthLedgerEntry.HealthCopy.unconfirmedCopyWait
        return hasWaited ? .removedInHealth : nil
    }

    /// A workout this device already saved (ADR 0005, "Edits and deletes"). Only the stored start and end
    /// matter; title or note edits never touch Health. A missing row never deletes a Health copy.
    private static func decideSaved(
        _ snapshot: AppleHealthWorkoutSnapshot?,
        entry: AppleHealthLedgerEntry,
        copy: AppleHealthLedgerEntry.HealthCopy,
        environment: AppleHealthEnvironment,
        discardLive: AppleHealthWorkoutAction?
    ) -> AppleHealthWorkoutDecision {
        let id = entry.workoutID
        // The same for either writer: Health files the Watch app's copy under the iPhone app, so the
        // iPhone replaces or deletes it directly (#464 device check).
        // A session for a workout that already has a copy: HealthKit handed it back after its recovery
        // timed out and the fallback saved. End it unsaved; the reconciler runs another pass for edits and deletes.
        guard discardLive == nil, let snapshot, environment.authorization == .authorized else {
            return AppleHealthWorkoutDecision(entry: entry, action: discardLive)
        }
        let isDeleted = snapshot.isDeleted || snapshot.status == .discarded
        switch entry.phase {
        case .saved where isDeleted, .deletingWithWorkout where isDeleted:
            return AppleHealthWorkoutDecision(entry: entry, action: .deleteSavedWorkout(workoutID: id))
        case .saved:
            guard
                environment.isSettingEnabled,
                snapshot.status == .completed,
                let endedAt = snapshot.endedAt,
                snapshot.startedAt != copy.startedAt || endedAt != copy.endedAt
            else { return AppleHealthWorkoutDecision(entry: entry, action: nil) }
            let version = AppleHealthSyncVersion.next(updatedAt: snapshot.updatedAt, lastWritten: copy.syncVersion)
            return AppleHealthWorkoutDecision(
                entry: entry,
                action: .replaceSavedWorkout(workoutID: id, startedAt: snapshot.startedAt, endedAt: endedAt, syncVersion: version)
            )
        case .deletedWithWorkout where !isDeleted && snapshot.status == .completed && environment.isSettingEnabled,
             .deletingWithWorkout where !isDeleted && snapshot.status == .completed && environment.isSettingEnabled:
            // The delete was reverted (for example by sync): save it again. If an interrupted delete left
            // the copy in place, the higher sync version replaces it rather than adding a second one.
            guard let endedAt = snapshot.endedAt else { return AppleHealthWorkoutDecision(entry: entry, action: nil) }
            let version = AppleHealthSyncVersion.next(updatedAt: snapshot.updatedAt, lastWritten: copy.syncVersion)
            return AppleHealthWorkoutDecision(
                entry: entry,
                action: .saveWorkout(workoutID: id, startedAt: snapshot.startedAt, endedAt: endedAt, syncVersion: version)
            )
        default:
            return AppleHealthWorkoutDecision(entry: entry, action: nil)
        }
    }

    /// A workout the paired device records (ADR 0005, "One writer per workout"). This device never saves
    /// it; it sends the paired device one durable command, finish or discard, and resends it until
    /// acknowledged.
    private static func decidePairedDevice(
        _ snapshot: AppleHealthWorkoutSnapshot?,
        entry: AppleHealthLedgerEntry,
        token: UUID,
        session: AppleHealthLedgerEntry.Session,
        environment: AppleHealthEnvironment,
        discardLive: AppleHealthWorkoutAction?
    ) -> AppleHealthWorkoutDecision {
        var entry = entry
        let pending: AppleHealthLedgerEntry.PendingCommand?
        if let snapshot, !snapshot.isDeleted, snapshot.status != .discarded {
            switch snapshot.status {
            case .active where !environment.allowsWriting || !snapshot.isVisible || session.hasExpired(at: environment.now):
                pending = .discard
            case .active:
                pending = nil
            case .completed:
                if environment.allowsWriting, let endedAt = snapshot.endedAt {
                    pending = .finish(startedAt: snapshot.startedAt, endedAt: endedAt, syncVersion: session.syncVersion)
                } else {
                    pending = .discard
                }
            case .discarded:
                pending = .discard
            }
        } else {
            pending = .discard
        }

        guard let pending else { return AppleHealthWorkoutDecision(entry: entry, action: discardLive) }
        entry.state = .awaitingPairedDevice(token: token, pending)
        let command = pending.watchCommand(workoutID: entry.workoutID, token: token)
        return AppleHealthWorkoutDecision(entry: entry, action: .sendWatchCommand(command))
    }

    private static func observedEntry(for snapshot: AppleHealthWorkoutSnapshot?) -> AppleHealthLedgerEntry? {
        // Active Workouts never sync (ADR 0004), so an active workout here was started on this device.
        guard let snapshot, snapshot.status == .active, !snapshot.isDeleted else { return nil }
        return AppleHealthLedgerEntry(workoutID: snapshot.workoutID, state: .observed(nil))
    }

    private static func decideActive(
        _ snapshot: AppleHealthWorkoutSnapshot,
        entry: AppleHealthLedgerEntry,
        isNewlyObserved: Bool,
        hasLiveSession: Bool,
        environment: AppleHealthEnvironment
    ) -> AppleHealthWorkoutDecision {
        var entry = entry
        let id = snapshot.workoutID
        let session = entry.session
        // Hidden by sign-out, or running too long: end it. The fallback saves the workout at finish.
        let endsLiveSession = hasLiveSession && (!snapshot.isVisible || session?.hasExpired(at: environment.now) == true)

        switch entry.state {
        case .recording, .sessionLost:
            // Setting turned off, or write permission revoked, after recording began: write nothing.
            guard environment.allowsWriting else {
                entry.state = .abandoned
                return AppleHealthWorkoutDecision(entry: entry, action: hasLiveSession ? .discardSession(workoutID: id) : nil)
            }
            if hasLiveSession, !endsLiveSession {
                // Still recording, or a session recovered after a relaunch: adopt it so it finishes normally.
                entry.state = .recording(session)
                return AppleHealthWorkoutDecision(entry: entry, action: nil)
            }
            // Ended above, or the session ended without Baros asking (a crash, a reboot, or another app's
            // session).
            entry.state = .sessionLost(session)
            return AppleHealthWorkoutDecision(entry: entry, action: endsLiveSession ? .discardSession(workoutID: id) : nil)

        case .launchingPairedDevice:
            if hasLiveSession, !endsLiveSession {
                return AppleHealthWorkoutDecision(entry: entry, action: nil)
            }
            // Ended above, or the app quit while launching the paired device, before any claim.
            entry.state = .observed(session)
            return AppleHealthWorkoutDecision(entry: entry, action: endsLiveSession ? .discardSession(workoutID: id) : nil)

        case .observed:
            if hasLiveSession {
                return AppleHealthWorkoutDecision(entry: entry, action: endsLiveSession ? .discardSession(workoutID: id) : nil)
            }
            // A live session starts only on the pass that first sees the workout, close to its start. A
            // workout seen earlier with writing off (the setting turned on mid-workout) gets the fallback save.
            let isFreshStart = environment.now.timeIntervalSince(snapshot.startedAt) <= AppleHealthEnvironment.liveStartWindow
            guard isNewlyObserved, environment.allowsWriting, snapshot.isVisible, isFreshStart else {
                return AppleHealthWorkoutDecision(entry: entry, action: nil)
            }
            let version = AppleHealthSyncVersion.next(updatedAt: snapshot.updatedAt, lastWritten: entry.lastWrittenVersion)
            let started = AppleHealthLedgerEntry.Session(startedAt: environment.now, syncVersion: version)
            if let availability = environment.watchAvailability, availability.skipReason == nil {
                // While connectivity activates, keep the first-start opportunity without choosing a writer.
                entry.state = .launchingPairedDevice(started)
                return AppleHealthWorkoutDecision(
                    entry: entry,
                    action: .launchWatch(workoutID: id, startedAt: snapshot.startedAt, syncVersion: version)
                )
            }
            entry.state = .recording(started)
            return AppleHealthWorkoutDecision(
                entry: entry,
                action: .startSession(workoutID: id, startedAt: snapshot.startedAt, syncVersion: version)
            )

        default:
            // `decide` routes every other state before this point. A Health bug must never crash Baros.
            return AppleHealthWorkoutDecision(entry: entry, action: nil)
        }
    }

    private static func decideCompleted(
        _ snapshot: AppleHealthWorkoutSnapshot,
        entry: AppleHealthLedgerEntry,
        hasLiveSession: Bool,
        environment: AppleHealthEnvironment
    ) -> AppleHealthWorkoutDecision {
        var entry = entry
        let id = snapshot.workoutID

        guard environment.allowsWriting, let endedAt = snapshot.endedAt else {
            // Finished while the setting is off or permission is missing: this workout is never written,
            // even if the setting is turned on later.
            entry.state = .abandoned
            return AppleHealthWorkoutDecision(entry: entry, action: hasLiveSession ? .discardSession(workoutID: id) : nil)
        }

        if hasLiveSession, entry.writer == .thisDevice {
            // A session recovered after a relaunch finishes like any other.
            entry.state = .recording(entry.session)
            return AppleHealthWorkoutDecision(entry: entry, action: .finishSession(workoutID: id, endedAt: endedAt))
        }

        let version = AppleHealthSyncVersion.next(updatedAt: snapshot.updatedAt, lastWritten: entry.lastWrittenVersion)
        entry.state = .sessionLost(entry.session)
        return AppleHealthWorkoutDecision(
            entry: entry,
            action: hasLiveSession
                ? .discardSession(workoutID: id)
                : .saveWorkout(workoutID: id, startedAt: snapshot.startedAt, endedAt: endedAt, syncVersion: version)
        )
    }
}
