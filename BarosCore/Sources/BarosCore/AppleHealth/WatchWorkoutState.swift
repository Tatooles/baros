import Foundation

/// The iPhone's permission for the Watch to save one workout, and only on a `finish` naming `token`.
public struct WatchClaim: Codable, Hashable, Sendable {
    public let workoutID: UUID
    let token: UUID
}

/// The Watch writer's decisions (ADR 0005, "Watch writer"). `handle(_:)` takes what happened and returns
/// what the Watch app should do; it never waits or reads the clock, so timers are effects that come back
/// as `.timerFired`.
///
/// The Watch saves only on a `finish` that names the claim's token. Every other ending discards, so a
/// lost or late message can never produce a Health copy.
public struct WatchWorkoutState: Equatable, Sendable {
    /// A workout session the Watch started or recovered.
    public struct Session: Equatable, Sendable {
        /// Names the session in the readiness handshake, so a claim can't land on another session.
        public let id: UUID
        /// What the screen counts from. While waiting for a claim it's the session's own start, which
        /// `abandonLaunch` also checks; the claim replaces it with the iPhone workout's start.
        var startDate: Date
        var heartRate: Int?
        var rest: WatchRestSnapshot?
        var restUpdatedAt = Date.distantPast
        /// When to buzz for the end of `rest`. Nil once the Watch has buzzed, or if the rest was cleared.
        var restAlertAt: Date?
    }

    public enum Phase: Equatable, Sendable {
        case idle
        /// Launched and mirrored but not claimed. It can never be saved, and ends if no claim comes.
        case waitingForClaim(Session)
        /// Claimed; collection and the sync metadata are still being set up.
        case settingUp(Session, WatchClaim)
        case recording(Session, WatchClaim)
        /// Saving after a finish. Nothing else may end the session until the outcome is known.
        case ending(Session, WatchClaim)
        /// No session: the iPhone gave up waiting for this Watch and records the workout itself (#553).
        case iPhoneRecording

        public var session: Session? {
            switch self {
            case .idle, .iPhoneRecording: nil
            case let .waitingForClaim(session), let .settingUp(session, _), let .recording(session, _),
                 let .ending(session, _): session
            }
        }

        var claim: WatchClaim? {
            switch self {
            case .idle, .waitingForClaim, .iPhoneRecording: nil
            case let .settingUp(_, claim), let .recording(_, claim), let .ending(_, claim): claim
            }
        }

        func replacing(_ session: Session) -> Phase {
            switch self {
            case .idle: .idle
            case .iPhoneRecording: .iPhoneRecording
            case .waitingForClaim: .waitingForClaim(session)
            case let .settingUp(_, claim): .settingUp(session, claim)
            case let .recording(_, claim): .recording(session, claim)
            case let .ending(_, claim): .ending(session, claim)
            }
        }
    }

    enum Recovery: Equatable, Sendable {
        case settled
        /// A claim was kept across a relaunch and recovery hasn't said whether its session survived.
        /// Commands for it wait; the first one starts the recovery wait.
        case pending(isWaitArmed: Bool)
    }

    /// What the Watch screen shows.
    public enum ScreenPhase: Equatable, Sendable {
        case idle
        case waitingForClaim
        case recording
        case ending
        /// The iPhone records this workout instead of the Watch.
        case recordingOnIPhone
    }

    /// Without a claim by then, end the session and tell a still-waiting phone to take over.
    static let claimDeadline: TimeInterval = 45
    static let maximumSessionAge: TimeInterval = 6 * 60 * 60
    /// After End, how long to wait for the iPhone's answer before discarding.
    static let endReplyTimeout: TimeInterval = 10
    /// How long commands for a kept claim wait for crash recovery before being answered.
    static let recoveryWait: TimeInterval = 15
    /// Readiness repeats until a claim or a decline arrives: data sent before the iPhone has adopted the
    /// mirrored session is dropped without an error, so a single send can be lost.
    static let readinessInterval: TimeInterval = 1
    static let heartRateInterval: TimeInterval = 5
    /// A rest that ended longer ago than this ends silently, such as one replayed after a reconnect.
    static let restAlertGrace: TimeInterval = 5
    /// Allows for clock differences between iPhone and Watch.
    static let clockTolerance: TimeInterval = 5
    /// How long the Watch says the iPhone is recording before showing its idle screen again. The Watch
    /// isn't told when the workout ends, so this outlasts a typical workout; OK clears it sooner.
    static let iPhoneRecordingNotice: TimeInterval = 3 * 60 * 60
    static let sessionTimers: Set<WatchWorkoutTimer> = [.readiness, .claimDeadline, .ageLimit, .endReply]

    public internal(set) var phase: Phase = .idle
    /// The claim kept across relaunches, so a recovered session knows it may be saved.
    var storedClaim: WatchClaim?
    var recovery: Recovery = .settled
    /// Commands that arrived while the session was setting up or recovery was pending, in arrival order.
    /// They're handled at the next flush (setup done, or recovery over), against whatever is current then.
    var heldCommands: [AppleHealthWatchCommand] = []
    public internal(set) var outcomes = WatchOutcomeMemory()
    var lastHeartRateSentAt = Date.distantPast

    /// A launch starts here: recovery is pending if a claim was kept.
    init(storedClaim: WatchClaim?, outcomes: WatchOutcomeMemory) {
        self.storedClaim = storedClaim
        self.outcomes = outcomes
        recovery = storedClaim == nil ? .settled : .pending(isWaitArmed: false)
    }

    public var screenPhase: ScreenPhase {
        switch phase {
        case .idle: .idle
        case .waitingForClaim: .waitingForClaim
        case .settingUp, .recording: .recording
        case .ending: .ending
        case .iPhoneRecording: .recordingOnIPhone
        }
    }

    /// A claim was kept across a relaunch and HealthKit hasn't said whether its session survived. A launch
    /// asks first: starting a session would end the kept one.
    public var isAwaitingRecovery: Bool { recovery != .settled }

    public var startDate: Date? { phase.session?.startDate }
    public var heartRate: Int? { phase.session?.heartRate }

    public var rest: WatchRestSnapshot? {
        guard case let .recording(session, claim) = phase, session.rest?.workoutID == claim.workoutID else { return nil }
        return session.rest
    }

    /// A new launch waits a few seconds for these to finish before deciding whether there's room.
    public var isSavingOrSettingUp: Bool {
        switch phase {
        case .settingUp, .ending: true
        case .idle, .waitingForClaim, .recording, .iPhoneRecording: false
        }
    }

    public mutating func handle(_ event: WatchWorkoutEvent) -> [WatchWorkoutEffect] {
        var effects: [WatchWorkoutEffect] = []
        switch event {
        case let .launchRequested(attemptedAt):
            switch phase {
            case .idle:
                break
            case .iPhoneRecording:
                phase = .idle
                effects.append(.cancelTimers([.iPhoneRecordingNotice]))
            case .waitingForClaim:
                // It can never be saved, so the new launch replaces it.
                discard(acknowledging: nil, &effects)
            case .settingUp, .recording, .ending:
                // Only a finish or discard from the iPhone may end a claimed session: the iPhone records
                // this workout itself.
                effects.append(.log("launch: no room (claimed session running)"))
                effects.append(.sendNow(.launchFailed(attemptedAt: attemptedAt)))
            }
        case let .sessionStartFailed(attemptedAt):
            effects.append(.sendNow(.launchFailed(attemptedAt: attemptedAt)))
        case let .sessionStarted(sessionID, startedAt):
            // The workout screen shows now; the claim corrects the start to the iPhone workout's. Deadlines
            // are armed before mirroring, so a slow mirror can't extend an unclaimed session.
            phase = .waitingForClaim(Session(id: sessionID, startDate: startedAt))
            effects += [
                .armTimer(.claimDeadline, after: Self.claimDeadline),
                .armTimer(.ageLimit, after: Self.maximumSessionAge),
                .log("launch: session started \(sessionID.uuidString.prefix(8)), mirroring"),
            ]
        case let .mirroringFinished(sessionID, succeeded, attemptedAt):
            if !succeeded { effects.append(.log("launch: mirroring failed twice")) }
            guard phase.session?.id == sessionID else { break }
            if succeeded {
                effects.append(.log("launch: mirrored, announcing readiness"))
                announceReadiness(&effects)
            } else {
                discard(acknowledging: nil, &effects)
                effects.append(.sendNow(.launchFailed(attemptedAt: attemptedAt)))
            }
        case let .received(message):
            receive(message, &effects)
        case let .setUpFinished(sessionID, failure):
            guard case let .settingUp(session, claim) = phase, session.id == sessionID else { break }
            if let failure {
                heldCommands = []
                discard(acknowledging: .failed, failure: failure, &effects)
            } else {
                phase = .recording(session, claim)
                flushHeldCommands(&effects)
            }
        case let .sessionFinished(claim, .failure(failure)) where isEnding(claim):
            // A session recovered after a crash may already have been saved, and can't be saved again.
            effects.append(.checkForSave(claim, afterFailure: failure))
        case let .sessionFinished(claim, result):
            if case let .ending(_, current) = phase, current == claim { clear(&effects) }
            switch result {
            case let .success(outcome):
                acknowledge(outcome, for: claim, &effects)
            case let .failure(failure):
                acknowledge(.failed, for: claim, failure: failure, &effects)
            }
        case let .sessionFailed(failedAt, failure):
            // For example, another workout app took over the Watch: nothing from this session is saved.
            switch phase {
            case .idle, .ending, .iPhoneRecording:
                break
            case .waitingForClaim:
                discard(acknowledging: nil, &effects)
                effects.append(.sendNow(.launchFailed(attemptedAt: failedAt)))
            case .settingUp, .recording:
                discard(acknowledging: .failed, failure: failure, &effects)
            }
        case let .endTapped(tappedAt):
            // The iPhone decides finish or discard; without an answer, nothing is saved.
            switch phase {
            case .settingUp, .ending:
                break // End has nothing to do (a confirmation may still be on screen).
            case let .recording(_, claim):
                effects += [
                    .send(.statusRequest(workoutID: claim.workoutID, token: claim.token, isEndRequest: true)),
                    .armTimer(.endReply, after: Self.endReplyTimeout),
                ]
            case .waitingForClaim:
                // Ended before the iPhone claimed it: the iPhone records the workout itself.
                discard(acknowledging: nil, &effects)
                effects.append(.sendNow(.launchFailed(attemptedAt: tappedAt)))
            case .idle, .iPhoneRecording:
                discard(acknowledging: nil, &effects)
            }
        case .noticeDismissed:
            guard case .iPhoneRecording = phase else { break }
            phase = .idle
            effects.append(.cancelTimers([.iPhoneRecordingNotice]))
        case let .heartRateCollected(beatsPerMinute, measuredAt, collectedAt):
            guard var session = phase.session else { break }
            session.heartRate = beatsPerMinute
            phase = phase.replacing(session)
            guard let claim = phase.claim, collectedAt.timeIntervalSince(lastHeartRateSentAt) >= Self.heartRateInterval
            else { break }
            lastHeartRateSentAt = collectedAt
            effects.append(.send(.heartRate(
                workoutID: claim.workoutID, beatsPerMinute: beatsPerMinute, measuredAt: measuredAt ?? collectedAt
            )))
        case let .timerFired(timer):
            timerFired(timer, &effects)
        case let .restAlertDue(date):
            alertIfRestEnded(by: date, &effects)
        case .nothingRecovered:
            checkForSaveOrFinishRecovery(&effects)
        case let .saveChecked(claim, failure?, isSaved):
            guard isEnding(claim) else { break }
            guard let isSaved else {
                // Health can't be read while the Watch is locked. Keep the claim and answer nothing: the
                // iPhone sends its finish again, and that checks again.
                phase = .idle
                recovery = .pending(isWaitArmed: false)
                effects.append(.cancelTimers(Self.sessionTimers))
                break
            }
            clear(&effects)
            acknowledge(isSaved ? .saved : .failed, for: claim, failure: isSaved ? nil : failure, &effects)
        case let .saveChecked(claim, nil, isSaved):
            // Recovery may have handed the session back meanwhile, and it's recording or saving now.
            guard case .pending = recovery, storedClaim == claim else { break }
            guard let isSaved else {
                // As above: the next command checks again.
                heldCommands = []
                recovery = .pending(isWaitArmed: false)
                effects.append(.cancelTimers([.recoveryWait]))
                break
            }
            storedClaim = nil
            effects.append(.clearStoredClaim)
            if isSaved {
                // The app quit after Health saved the workout and before the outcome was kept.
                heldCommands = []
                acknowledge(.saved, for: claim, &effects)
            }
            finishAwaitingRecovery(&effects)
        case let .sessionRecovered(sessionID, startedAt, recoveredAt):
            guard let claim = storedClaim else {
                // Never claimed, so it can never be saved.
                discard(acknowledging: nil, &effects)
                finishAwaitingRecovery(&effects)
                break
            }
            // The age limit counts from the session's original start.
            let startDate = startedAt ?? recoveredAt
            phase = .recording(Session(id: sessionID, startDate: startDate), claim)
            let age = recoveredAt.timeIntervalSince(startDate)
            effects.append(.armTimer(.ageLimit, after: max(0, Self.maximumSessionAge - age)))
            // The session survived, so its claim is live: held commands run now. Saving doesn't wait for the
            // mirror, so a finish held here can't outlast End's reply timeout.
            finishAwaitingRecovery(&effects)
        case let .recoveredSessionMirrored(sessionID):
            // Only a session still recording asks; one that a held command is saving or ended has its answer.
            if case let .recording(session, claim) = phase, session.id == sessionID {
                effects.append(.send(.statusRequest(workoutID: claim.workoutID, token: claim.token, isEndRequest: false)))
            }
        }
        return effects
    }

    private mutating func receive(_ message: WatchWorkoutMessage, _ effects: inout [WatchWorkoutEffect]) {
        switch message {
        case let .claim(workoutID, startedAt, token, syncVersion, sessionID):
            let claim = WatchClaim(workoutID: workoutID, token: token)
            // A claim for a workout this Watch already answered (a command that arrived first, over another
            // channel) is never bound: nothing would ever end that recording.
            guard case var .waitingForClaim(session) = phase, session.id == sessionID, outcomes.entry(for: claim) == nil
            else {
                let isSessionMatch = phase.session?.id == sessionID
                effects.append(.log("claim ignored: phase \(screenPhase), claimed \(phase.claim != nil), session match \(isSessionMatch)"))
                return
            }
            effects.append(.log("claim received"))
            session.startDate = startedAt
            phase = .settingUp(session, claim)
            storedClaim = claim
            // Replaces a kept claim that Health couldn't be read for, so nothing waits for its recovery.
            if recovery != .settled {
                recovery = .settled
                effects.append(.cancelTimers([.recoveryWait]))
            }
            effects += [
                .cancelTimers([.claimDeadline, .readiness]),
                .storeClaim(claim),
                .setUp(sessionID: session.id, startedAt: startedAt, workoutID: workoutID, syncVersion: syncVersion),
            ]
        case let .command(command):
            effects.append(.log("\(command.isFinish ? "finish" : "discard") received"))
            handle(command, &effects)
        case let .declineClaim(sessionID, isIPhoneRecording):
            // The iPhone isn't waiting for this session (for example, its launch timed out).
            guard case let .waitingForClaim(session) = phase, session.id == sessionID else { return }
            effects.append(.log("declined by iPhone: ending\(isIPhoneRecording == true ? ", iPhone records" : "")"))
            discard(acknowledging: nil, &effects)
            if isIPhoneRecording == true { showIPhoneRecording(&effects) }
        case let .abandonLaunch(requestedAt, abandonedAt, isIPhoneRecording):
            // The iPhone gave up on this launch before hearing from this session, and records it itself.
            guard
                case let .waitingForClaim(session) = phase,
                session.startDate >= requestedAt.addingTimeInterval(-Self.clockTolerance),
                session.startDate <= abandonedAt
            else {
                effects.append(.log("abandonLaunch ignored: phase \(screenPhase), claimed \(phase.claim != nil)"))
                return
            }
            effects.append(.log("abandonLaunch: ending\(isIPhoneRecording == true ? ", iPhone records" : "")"))
            discard(acknowledging: nil, &effects)
            if isIPhoneRecording == true { showIPhoneRecording(&effects) }
        case let .rest(snapshot, updatedAt):
            // A mirror can deliver the current rest before its claim. Keep it on this session only,
            // and never show it until the recording's workout ID matches.
            guard var session = phase.session, updatedAt > session.restUpdatedAt,
                  phase.claim == nil || phase.claim?.workoutID == snapshot.workoutID else { return }
            session.rest = snapshot
            session.restUpdatedAt = updatedAt
            if let end = snapshot.interval?.end {
                session.restAlertAt = end
                effects.append(.armRestAlert(at: end))
            } else if let end = session.restAlertAt, updatedAt < end {
                // Skipped. An open iPhone also clears a rest the moment it ends, which can arrive just before
                // the Watch's own alert is due, so that alert stays armed.
                session.restAlertAt = nil
            }
            phase = phase.replacing(session)
        case let .continueRecording(workoutID):
            guard phase.claim?.workoutID == workoutID else { return }
            effects.append(.cancelTimers([.endReply]))
        case .acknowledged, .statusRequest, .heartRate, .readyForClaim, .launchFailed:
            break // Watch → iPhone only.
        }
    }

    private mutating func alertIfRestEnded(by date: Date, _ effects: inout [WatchWorkoutEffect]) {
        guard var session = phase.session, let end = session.restAlertAt, end <= date else { return }
        let isShowingRest = rest != nil
        session.restAlertAt = nil
        phase = phase.replacing(session)
        if isShowingRest, date.timeIntervalSince(end) < Self.restAlertGrace { effects.append(.playRestAlert) }
    }

    private mutating func handle(_ command: AppleHealthWatchCommand, _ effects: inout [WatchWorkoutEffect]) {
        if case let .settingUp(_, claim) = phase, claim.workoutID == command.workoutID {
            heldCommands.append(command)
            if command.isFinish { effects.append(.cancelTimers([.endReply])) }
            return
        }
        if case let .pending(isWaitArmed) = recovery, storedClaim?.workoutID == command.workoutID {
            heldCommands.append(command)
            if !isWaitArmed {
                recovery = .pending(isWaitArmed: true)
                effects.append(.armTimer(.recoveryWait, after: Self.recoveryWait))
            }
            return
        }
        switch phase {
        case let .recording(session, claim) where claim == command.claim:
            switch command {
            case let .finish(_, _, endedAt):
                phase = .ending(session, claim)
                // Nothing else may end this session while it saves.
                effects += [.cancelTimers([.claimDeadline, .ageLimit, .endReply]), .finish(claim, endedAt: endedAt)]
            case .discard:
                discard(acknowledging: .discarded, &effects)
            }
        case let .ending(_, claim) where claim == command.claim:
            break // Already finishing; the outcome follows.
        default:
            // Not this session's claim: repeat an earlier answer, or report there's nothing to save. It's
            // remembered, so a claim for this workout that arrives later is refused.
            if let entry = outcomes.entry(for: command.claim) {
                acknowledge(entry.outcome, for: command.claim, failure: entry.failure, &effects)
            } else if command.isFinish {
                acknowledge(.failed, for: command.claim, failure: .missingSession, &effects)
            } else {
                acknowledge(.discarded, for: command.claim, &effects)
            }
        }
    }

    private mutating func timerFired(_ timer: WatchWorkoutTimer, _ effects: inout [WatchWorkoutEffect]) {
        switch timer {
        case .readiness:
            announceReadiness(&effects)
        case .claimDeadline:
            guard case let .waitingForClaim(session) = phase else { return }
            effects.append(.log("claim deadline passed: ending"))
            discard(acknowledging: nil, &effects)
            effects.append(.sendNow(.launchFailed(attemptedAt: session.startDate)))
        case .ageLimit:
            switch phase {
            case .idle, .ending, .iPhoneRecording: break // Cancelled when the finish began.
            case .waitingForClaim, .settingUp, .recording: discard(acknowledging: .discarded, &effects)
            }
        case .endReply:
            guard case .recording = phase else { return }
            discard(acknowledging: .discarded, &effects)
        case .recoveryWait:
            checkForSaveOrFinishRecovery(&effects)
        case .iPhoneRecordingNotice:
            guard case .iPhoneRecording = phase else { return }
            phase = .idle
        }
    }

    /// After the session ended: say the iPhone records this workout, instead of the idle screen that asks
    /// the person to start one there.
    private mutating func showIPhoneRecording(_ effects: inout [WatchWorkoutEffect]) {
        phase = .iPhoneRecording
        effects.append(.armTimer(.iPhoneRecordingNotice, after: Self.iPhoneRecordingNotice))
    }

    private func announceReadiness(_ effects: inout [WatchWorkoutEffect]) {
        guard case let .waitingForClaim(session) = phase else { return }
        let message = WatchWorkoutMessage.readyForClaim(sessionID: session.id, sessionStartedAt: session.startDate)
        effects += [.send(message), .sendNow(message), .armTimer(.readiness, after: Self.readinessInterval)]
    }

    /// Ends the session, saving nothing. With an outcome, reports it for the claim, if there is one.
    private mutating func discard(
        acknowledging outcome: AppleHealthWatchOutcome?, failure: AppleHealthWatchFailure? = nil, _ effects: inout [WatchWorkoutEffect]
    ) {
        let claim = phase.claim
        effects.append(.discardSession)
        clear(&effects)
        if let outcome, let claim { acknowledge(outcome, for: claim, failure: failure, &effects) }
    }

    private mutating func clear(_ effects: inout [WatchWorkoutEffect]) {
        phase = .idle
        storedClaim = nil
        effects += [.cancelTimers(Self.sessionTimers), .clearStoredClaim]
    }

    /// Reports what this Watch did with a claim, and remembers it for repeated commands.
    private mutating func acknowledge(
        _ outcome: AppleHealthWatchOutcome,
        for claim: WatchClaim,
        failure: AppleHealthWatchFailure? = nil,
        _ effects: inout [WatchWorkoutEffect]
    ) {
        outcomes.remember(outcome, for: claim, failure: failure)
        effects += [
            .rememberOutcome(outcome, for: claim),
            .send(.acknowledged(workoutID: claim.workoutID, token: claim.token, outcome: outcome, failure: failure)),
        ]
    }

    private func isEnding(_ claim: WatchClaim) -> Bool {
        if case let .ending(_, current) = phase, current == claim { true } else { false }
    }

    /// No session came back for a kept claim. Its workout may still have been saved just before the app quit,
    /// so Health is asked before anything is answered.
    private mutating func checkForSaveOrFinishRecovery(_ effects: inout [WatchWorkoutEffect]) {
        if let storedClaim, phase.claim == nil {
            effects.append(.checkForSave(storedClaim, afterFailure: nil))
        } else {
            finishAwaitingRecovery(&effects)
        }
    }

    private mutating func finishAwaitingRecovery(_ effects: inout [WatchWorkoutEffect]) {
        guard case .pending = recovery else { return }
        recovery = .settled
        effects.append(.cancelTimers([.recoveryWait]))
        flushHeldCommands(&effects)
    }

    private mutating func flushHeldCommands(_ effects: inout [WatchWorkoutEffect]) {
        let held = heldCommands
        heldCommands = []
        for command in held { handle(command, &effects) }
    }
}

public enum WatchWorkoutTimer: Hashable, Sendable {
    /// Repeats readiness while waiting for a claim.
    case readiness
    case claimDeadline
    case endReply
    case recoveryWait
    case ageLimit
    /// Ends the "Recording on your iPhone" screen.
    case iPhoneRecordingNotice
}

public enum WatchWorkoutEvent: Equatable, Sendable {
    /// The iPhone launched the app into a workout, after any session that was saving or setting up had a
    /// few seconds to finish.
    case launchRequested(at: Date)
    /// HealthKit refused to create the session.
    case sessionStartFailed(attemptedAt: Date)
    case sessionStarted(sessionID: UUID, at: Date)
    case mirroringFinished(sessionID: UUID, succeeded: Bool, attemptedAt: Date)
    case received(WatchWorkoutMessage)
    case setUpFinished(sessionID: UUID, failure: AppleHealthWatchFailure?)
    case sessionFinished(WatchClaim, Result<AppleHealthWatchOutcome, AppleHealthWatchFailure>)
    case sessionFailed(at: Date, reason: AppleHealthWatchFailure = .session)
    case endTapped(at: Date)
    /// OK on the "Recording on your iPhone" screen.
    case noticeDismissed
    case heartRateCollected(beatsPerMinute: Int, measuredAt: Date?, at: Date)
    case timerFired(WatchWorkoutTimer)
    /// The time from `.armRestAlert` came. Ignored if that rest has since been cleared, extended or replaced.
    case restAlertDue(at: Date)
    /// Crash recovery found no session to reattach.
    case nothingRecovered
    /// The answer to `.checkForSave`, with its `afterFailure`. `isSaved` is `nil` if Health couldn't be read.
    case saveChecked(WatchClaim, afterFailure: AppleHealthWatchFailure?, isSaved: Bool?)
    case sessionRecovered(sessionID: UUID, startedAt: Date?, at: Date)
    /// The recovered session's single mirroring attempt finished, whether or not it succeeded.
    case recoveredSessionMirrored(sessionID: UUID)
}

public enum WatchWorkoutEffect: Equatable, Sendable {
    /// Begin collection at `startedAt` and add the workout's sync metadata, then report `.setUpFinished`.
    case setUp(sessionID: UUID, startedAt: Date, workoutID: UUID, syncVersion: Int64)
    /// Stop at `endedAt`, save, end the session, then report `.sessionFinished`.
    case finish(WatchClaim, endedAt: Date)
    /// End the current session, if any, and discard its data.
    case discardSession
    /// Look for the claim's workout in Health, then report `.saveChecked`. `afterFailure` is why saving failed,
    /// or `nil` when no session came back to save.
    case checkForSave(WatchClaim, afterFailure: AppleHealthWatchFailure?)
    /// Over the current session's mirror, if there is one, and also queued if the message is durable.
    case send(WatchWorkoutMessage)
    /// WatchConnectivity `sendMessage`, for messages that matter only while the iPhone is reachable.
    case sendNow(WatchWorkoutMessage)
    case storeClaim(WatchClaim)
    case clearStoredClaim
    /// Persist `outcomes`, which now include this one.
    case rememberOutcome(AppleHealthWatchOutcome, for: WatchClaim)
    /// Replaces a running timer of the same kind.
    case armTimer(WatchWorkoutTimer, after: TimeInterval)
    case cancelTimers(Set<WatchWorkoutTimer>)
    /// Report `.restAlertDue` at this time. Replaces an earlier one.
    case armRestAlert(at: Date)
    /// Tap the wrist: rest is over.
    case playRestAlert
    /// A `WatchDiagnostics` line.
    case log(String)
}

private extension AppleHealthWatchCommand {
    var claim: WatchClaim {
        switch self {
        case let .finish(workoutID, token, _), let .discard(workoutID, token): WatchClaim(workoutID: workoutID, token: token)
        }
    }

    var isFinish: Bool {
        if case .finish = self { true } else { false }
    }
}
