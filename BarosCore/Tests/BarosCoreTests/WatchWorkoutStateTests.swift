import Foundation
import XCTest
@testable import BarosCore

/// The Watch writer's rules (ADR 0005, "Watch writer"), one row per behavior.
final class WatchWorkoutStateTests: XCTestCase {
    private typealias State = WatchWorkoutState

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let sessionID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    private let otherSessionID = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    private let claim = WatchClaim(
        workoutID: UUID(uuidString: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")!,
        token: UUID(uuidString: "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB")!
    )
    private let otherToken = UUID(uuidString: "CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC")!
    private let otherWorkoutID = UUID(uuidString: "DDDDDDDD-DDDD-4DDD-8DDD-DDDDDDDDDDDD")!

    /// The iPhone workout began a few seconds before the Watch session.
    private var workoutStart: Date { now.addingTimeInterval(-3) }
    private var endedAt: Date { now.addingTimeInterval(1800) }
    private var finish: AppleHealthWatchCommand { .finish(workoutID: claim.workoutID, token: claim.token, endedAt: endedAt) }
    private var discard: AppleHealthWatchCommand { .discard(workoutID: claim.workoutID, token: claim.token) }

    // MARK: States

    private var launched: State.Session { State.Session(id: sessionID, startDate: now) }
    private var claimed: State.Session { State.Session(id: sessionID, startDate: workoutStart) }
    private var idle: State { State(phase: .idle) }
    private var waiting: State { State(phase: .waitingForClaim(launched)) }
    private var settingUp: State { State(phase: .settingUp(claimed, claim), storedClaim: claim) }
    private var recording: State { State(phase: .recording(claimed, claim), storedClaim: claim) }
    private var ending: State { State(phase: .ending(claimed, claim), storedClaim: claim) }
    /// Relaunched with a kept claim, before recovery reports.
    private var kept: State { State(storedClaim: claim, outcomes: WatchOutcomeMemory()) }

    private func remembering(
        _ entry: (WatchClaim, AppleHealthWatchOutcome), failure: AppleHealthWatchFailure? = nil, in state: State? = nil
    ) -> State {
        var state = state ?? idle
        let (claim, outcome) = entry
        state.outcomes.remember(outcome, for: claim, failure: failure)
        return state
    }

    // MARK: Effects that recur

    private var sessionCleared: [WatchWorkoutEffect] { [.cancelTimers(State.sessionTimers), .clearStoredClaim] }
    private var discarded: [WatchWorkoutEffect] { [.discardSession] + sessionCleared }
    private var saving: [WatchWorkoutEffect] {
        [.cancelTimers([.claimDeadline, .ageLimit, .endReply]), .finish(claim, endedAt: endedAt)]
    }

    private func acknowledged(
        _ outcome: AppleHealthWatchOutcome, _ claim: WatchClaim, failure: AppleHealthWatchFailure? = nil
    ) -> [WatchWorkoutEffect] {
        [
            .rememberOutcome(outcome, for: claim),
            .send(.acknowledged(workoutID: claim.workoutID, token: claim.token, outcome: outcome, failure: failure)),
        ]
    }

    private func launchFailed(_ date: Date) -> WatchWorkoutEffect {
        .sendNow(.launchFailed(attemptedAt: date))
    }

    // MARK: Table

    private struct Row {
        let name: String
        let state: State
        let event: WatchWorkoutEvent
        let expected: State
        let effects: [WatchWorkoutEffect]
        let line: UInt
    }

    private func row(
        _ name: String,
        _ state: State,
        _ event: WatchWorkoutEvent,
        _ expected: State,
        _ effects: [WatchWorkoutEffect],
        line: UInt = #line
    ) -> Row {
        Row(name: name, state: state, event: event, expected: expected, effects: effects, line: line)
    }

    /// Log lines are debug diagnostics, not behavior, so they're left out.
    private func check(_ rows: [Row]) {
        for row in rows {
            var state = row.state
            let effects = state.handle(row.event).filter { if case .log = $0 { false } else { true } }
            XCTAssertEqual(state, row.expected, row.name, line: row.line)
            XCTAssertEqual(effects, row.effects, row.name, line: row.line)
        }
    }

    // MARK: Behaviors

    func testLaunch() {
        let attemptedAt = now.addingTimeInterval(-2)
        let ready = WatchWorkoutMessage.readyForClaim(sessionID: sessionID, sessionStartedAt: now)
        let announced: [WatchWorkoutEffect] = [.send(ready), .sendNow(ready), .armTimer(.readiness, after: 1)]
        check([
            row("idle has room", idle, .launchRequested(at: attemptedAt), idle, []),
            row("an unclaimed session is replaced", waiting, .launchRequested(at: attemptedAt), idle, discarded),
            row("no room while setting up", settingUp, .launchRequested(at: attemptedAt), settingUp, [launchFailed(attemptedAt)]),
            row("no room while recording", recording, .launchRequested(at: attemptedAt), recording, [launchFailed(attemptedAt)]),
            row("no room while saving", ending, .launchRequested(at: attemptedAt), ending, [launchFailed(attemptedAt)]),
            row("HealthKit refused the session", idle, .sessionStartFailed(attemptedAt: attemptedAt), idle, [launchFailed(attemptedAt)]),
            row(
                "a started session waits 45 s for its claim, and 6 h at most",
                idle, .sessionStarted(sessionID: sessionID, at: now),
                waiting, [.armTimer(.claimDeadline, after: 45), .armTimer(.ageLimit, after: 21600)]
            ),
            row(
                "mirrored: readiness is announced",
                waiting, .mirroringFinished(sessionID: sessionID, succeeded: true, attemptedAt: attemptedAt),
                waiting, announced
            ),
            row("readiness repeats every second while unclaimed", waiting, .timerFired(.readiness), waiting, announced),
            row("readiness stops once claimed", settingUp, .timerFired(.readiness), settingUp, []),
            row(
                "mirroring failed twice: the launch fails",
                waiting, .mirroringFinished(sessionID: sessionID, succeeded: false, attemptedAt: attemptedAt),
                idle, discarded + [launchFailed(attemptedAt)]
            ),
            row(
                "a replaced session's mirroring failure is ignored",
                waiting, .mirroringFinished(sessionID: otherSessionID, succeeded: false, attemptedAt: attemptedAt),
                waiting, []
            ),
            row(
                "a replaced session's readiness isn't announced",
                waiting, .mirroringFinished(sessionID: otherSessionID, succeeded: true, attemptedAt: attemptedAt),
                waiting, []
            ),
        ])
    }

    func testClaim() {
        func claimMessage(sessionID: UUID) -> WatchWorkoutEvent {
            .received(.claim(
                workoutID: claim.workoutID, startedAt: workoutStart, token: claim.token, syncVersion: 3, sessionID: sessionID
            ))
        }
        let answered = remembering((claim, .discarded), in: waiting)
        check([
            row(
                "the claim binds to the session that reported ready, which shows the workout's start",
                waiting, claimMessage(sessionID: sessionID), settingUp,
                [
                    .cancelTimers([.claimDeadline, .readiness]),
                    .storeClaim(claim),
                    .setUp(sessionID: sessionID, startedAt: workoutStart, workoutID: claim.workoutID, syncVersion: 3),
                ]
            ),
            row("a claim naming another session is ignored", waiting, claimMessage(sessionID: otherSessionID), waiting, []),
            row("a claim for a workout already answered is refused", answered, claimMessage(sessionID: sessionID), answered, []),
            row("a second claim is ignored", recording, claimMessage(sessionID: sessionID), recording, []),
            row("a claim with no session is ignored", idle, claimMessage(sessionID: sessionID), idle, []),
            row("an unclaimed session ends and tells the phone to fall back", waiting, .timerFired(.claimDeadline), idle, discarded + [launchFailed(now)]),
            row("the deadline is moot once claimed", settingUp, .timerFired(.claimDeadline), settingUp, []),
            row("the iPhone declines this session", waiting, .received(.declineClaim(sessionID: sessionID)), idle, discarded),
            row("a decline for another session is ignored", waiting, .received(.declineClaim(sessionID: otherSessionID)), waiting, []),
            row("a decline after the claim is ignored", recording, .received(.declineClaim(sessionID: sessionID)), recording, []),
        ])
    }

    /// #553: the iPhone gave up waiting and records the workout itself. The Watch says so, instead of the
    /// idle screen that asks the person to start the workout they already started.
    func testRecordingOnIPhone() {
        let notice: [WatchWorkoutEffect] = [.armTimer(.iPhoneRecordingNotice, after: 3 * 60 * 60)]
        let onIPhone = State(phase: .iPhoneRecording)
        func abandon(isIPhoneRecording: Bool) -> WatchWorkoutEvent {
            .received(.abandonLaunch(
                requestedAt: now.addingTimeInterval(-90), abandonedAt: now.addingTimeInterval(1), isIPhoneRecording: isIPhoneRecording
            ))
        }
        let declined = WatchWorkoutEvent.received(.declineClaim(sessionID: sessionID, isIPhoneRecording: true))
        check([
            row("declined because the iPhone records: ends and says so", waiting, declined, onIPhone, discarded + notice),
            row("abandoned because the iPhone records: ends and says so", waiting, abandon(isIPhoneRecording: true), onIPhone, discarded + notice),
            row(
                "declined because the workout ended: idle",
                waiting, .received(.declineClaim(sessionID: sessionID, isIPhoneRecording: false)), idle, discarded
            ),
            row("abandoned because the workout ended: idle", waiting, abandon(isIPhoneRecording: false), idle, discarded),
            row("a claimed session isn't declined", recording, declined, recording, []),
            row("OK returns to the idle screen", onIPhone, .noticeDismissed, idle, [.cancelTimers([.iPhoneRecordingNotice])]),
            row("after a while it returns to the idle screen", onIPhone, .timerFired(.iPhoneRecordingNotice), idle, []),
            row("a stale notice timer is ignored", waiting, .timerFired(.iPhoneRecordingNotice), waiting, []),
            row("OK is ignored elsewhere", waiting, .noticeDismissed, waiting, []),
            row("a new launch replaces it", onIPhone, .launchRequested(at: now), idle, [.cancelTimers([.iPhoneRecordingNotice])]),
            row("a session failure leaves it", onIPhone, .sessionFailed(at: now), onIPhone, []),
        ])
    }

    /// The waiting session started at `now`.
    func testAbandonLaunch() {
        func abandon(requestedAfter requested: TimeInterval, abandonedAfter abandoned: TimeInterval) -> WatchWorkoutEvent {
            .received(.abandonLaunch(requestedAt: now.addingTimeInterval(requested), abandonedAt: now.addingTimeInterval(abandoned)))
        }
        check([
            row("started after the request: ends", waiting, abandon(requestedAfter: -10, abandonedAfter: 10), idle, discarded),
            row(
                "started up to 5 s before the request (clock difference): ends",
                waiting, abandon(requestedAfter: 5, abandonedAfter: 10), idle, discarded
            ),
            row("started earlier than that: another launch's", waiting, abandon(requestedAfter: 6, abandonedAfter: 10), waiting, []),
            row("started as the iPhone gave up: ends", waiting, abandon(requestedAfter: -10, abandonedAfter: 0), idle, discarded),
            row("started after the iPhone gave up: a later launch's", waiting, abandon(requestedAfter: -10, abandonedAfter: -1), waiting, []),
            row("claimed: kept", recording, abandon(requestedAfter: -10, abandonedAfter: 10), recording, []),
        ])
    }

    func testSetUp() {
        let oldTokenDiscard = AppleHealthWatchCommand.discard(workoutID: claim.workoutID, token: otherToken)
        let otherWorkout = WatchClaim(workoutID: otherWorkoutID, token: claim.token)
        var held = settingUp
        held.heldCommands = [finish, discard]
        check([
            row("a finish while setting up waits", settingUp, .received(.command(finish)), heldCommands([finish], in: settingUp), [.cancelTimers([.endReply])]),
            row(
                "a command for the workout with another token waits too",
                settingUp, .received(.command(oldTokenDiscard)), heldCommands([oldTokenDiscard], in: settingUp), []
            ),
            row(
                "a command for another workout is answered at once",
                settingUp, .received(.command(.discard(workoutID: otherWorkoutID, token: claim.token))),
                remembering((otherWorkout, .discarded), in: settingUp), acknowledged(.discarded, otherWorkout)
            ),
            row("set up: recording", settingUp, .setUpFinished(sessionID: sessionID, failure: nil), recording, []),
            row(
                "set up: held commands run in order (the discard waits for the save)",
                held, .setUpFinished(sessionID: sessionID, failure: nil), ending, saving
            ),
            row(
                "setup failed: held commands are dropped and the failure reported",
                heldCommands([finish], in: settingUp), .setUpFinished(sessionID: sessionID, failure: .beginCollection),
                remembering((claim, .failed), failure: .beginCollection),
                discarded + acknowledged(.failed, claim, failure: .beginCollection)
            ),
            row("another session's setup is ignored", settingUp, .setUpFinished(sessionID: otherSessionID, failure: nil), settingUp, []),
        ])
    }

    func testFinishAndDiscard() {
        let oldToken = WatchClaim(workoutID: claim.workoutID, token: otherToken)
        check([
            row("finish saves", recording, .received(.command(finish)), ending, saving),
            row(
                "saved: reported once the session has ended",
                ending, .sessionFinished(claim, .success(.savedWhileLocked)),
                remembering((claim, .savedWhileLocked)), sessionCleared + acknowledged(.savedWhileLocked, claim)
            ),
            row(
                "saving failed: Health is checked first, since a recovered session may already be saved",
                ending, .sessionFinished(claim, .failure(.endCollection)), ending, [.checkForSave(claim, afterFailure: .endCollection)]
            ),
            row(
                "saving failed but Health has the workout: it's reported saved",
                ending, .saveChecked(claim, afterFailure: .endCollection, isSaved: true),
                remembering((claim, .saved)), sessionCleared + acknowledged(.saved, claim)
            ),
            row(
                "saving failed and Health can't be read: nothing is answered, and the claim is kept for the next finish",
                ending, .saveChecked(claim, afterFailure: .endCollection, isSaved: nil), kept, [.cancelTimers(State.sessionTimers)]
            ),
            row(
                "the reason survives clearing the session even if saving never started",
                ending, .saveChecked(claim, afterFailure: .stopTimedOut, isSaved: false),
                remembering((claim, .failed), failure: .stopTimedOut),
                sessionCleared + acknowledged(.failed, claim, failure: .stopTimedOut)
            ),
            row(
                "discard ends without saving",
                recording, .received(.command(discard)),
                remembering((claim, .discarded)), discarded + acknowledged(.discarded, claim)
            ),
            row("a command while saving waits for the outcome", ending, .received(.command(discard)), ending, []),
            row(
                "a finish naming an old token is answered failed and the session keeps recording",
                recording, .received(.command(.finish(workoutID: claim.workoutID, token: otherToken, endedAt: endedAt))),
                remembering((oldToken, .failed), failure: .missingSession, in: recording),
                acknowledged(.failed, oldToken, failure: .missingSession)
            ),
            row(
                "a discard with no session is answered discarded",
                idle, .received(.command(discard)), remembering((claim, .discarded)), acknowledged(.discarded, claim)
            ),
            row(
                "a finish with no session is answered failed",
                idle, .received(.command(finish)), remembering((claim, .failed), failure: .missingSession),
                acknowledged(.failed, claim, failure: .missingSession)
            ),
            row(
                "a repeated command gets the remembered answer",
                remembering((claim, .saved)), .received(.command(discard)), remembering((claim, .saved)), acknowledged(.saved, claim)
            ),
        ])
    }

    func testEndButton() {
        var keptAndIdle = kept
        keptAndIdle.storedClaim = nil
        check([
            row(
                "End asks the iPhone, which has 10 s to answer",
                recording, .endTapped(at: now),
                recording,
                [
                    .send(.statusRequest(workoutID: claim.workoutID, token: claim.token, isEndRequest: true)),
                    .armTimer(.endReply, after: 10),
                ]
            ),
            row(
                "no answer: discards",
                recording, .timerFired(.endReply),
                remembering((claim, .discarded)), discarded + acknowledged(.discarded, claim)
            ),
            row(
                "the iPhone says keep recording",
                recording, .received(.continueRecording(workoutID: claim.workoutID)), recording, [.cancelTimers([.endReply])]
            ),
            row(
                "keep recording for another workout is ignored",
                recording, .received(.continueRecording(workoutID: otherWorkoutID)), recording, []
            ),
            row("End while setting up does nothing", settingUp, .endTapped(at: now), settingUp, []),
            row("End while saving does nothing", ending, .endTapped(at: now), ending, []),
            row("the reply deadline is moot while saving", ending, .timerFired(.endReply), ending, []),
            row(
                "End before the claim ends the launch",
                waiting, .endTapped(at: endedAt), idle, discarded + [launchFailed(endedAt)]
            ),
            row("End while idle forgets a claim kept for recovery", kept, .endTapped(at: now), keptAndIdle, discarded),
        ])
    }

    func testRecovery() {
        let recovered = State.Session(id: sessionID, startDate: workoutStart)
        let otherWorkout = WatchClaim(workoutID: otherWorkoutID, token: claim.token)
        var waitArmed = kept
        waitArmed.recovery = .pending(isWaitArmed: true)
        let settledAfterRecovery = State(phase: .recording(recovered, claim), storedClaim: claim)
        let otherClaim = WatchClaim(workoutID: otherWorkoutID, token: otherToken)
        var waitingWithKeptClaim = kept
        waitingWithKeptClaim.phase = .waitingForClaim(launched)

        XCTAssertTrue(kept.isAwaitingRecovery, "a kept claim waits for recovery, and a launch asks first")
        XCTAssertFalse(State(storedClaim: nil, outcomes: WatchOutcomeMemory()).isAwaitingRecovery)

        check([
            row(
                "commands for the kept claim wait, and start the 15 s recovery wait",
                kept, .received(.command(finish)), heldCommands([finish], in: waitArmed), [.armTimer(.recoveryWait, after: 15)]
            ),
            row(
                "later ones don't restart it",
                heldCommands([finish], in: waitArmed), .received(.command(discard)), heldCommands([finish, discard], in: waitArmed), []
            ),
            row(
                "commands for other workouts are answered",
                kept, .received(.command(.discard(workoutID: otherWorkoutID, token: claim.token))),
                remembering((otherWorkout, .discarded), in: kept), acknowledged(.discarded, otherWorkout)
            ),
            row(
                "a recovered session with a kept claim records, aged from its original start, and recovery is over",
                kept, .sessionRecovered(sessionID: sessionID, startedAt: workoutStart, at: now),
                settledAfterRecovery, [.armTimer(.ageLimit, after: 21597), .cancelTimers([.recoveryWait])]
            ),
            row(
                "a recovered session with no start counts from now",
                kept, .sessionRecovered(sessionID: sessionID, startedAt: nil, at: now),
                State(phase: .recording(launched, claim), storedClaim: claim),
                [.armTimer(.ageLimit, after: 21600), .cancelTimers([.recoveryWait])]
            ),
            row(
                "a recovered session past the age limit ends at once",
                kept, .sessionRecovered(sessionID: sessionID, startedAt: now.addingTimeInterval(-7 * 3600), at: now),
                State(
                    phase: .recording(State.Session(id: sessionID, startDate: now.addingTimeInterval(-7 * 3600)), claim),
                    storedClaim: claim
                ),
                [.armTimer(.ageLimit, after: 0), .cancelTimers([.recoveryWait])]
            ),
            row(
                // End's reply times out in 10 s, sooner than a slow mirror can finish.
                "held commands run once the session is back, without waiting for the mirror",
                heldCommands([finish], in: waitArmed), .sessionRecovered(sessionID: sessionID, startedAt: workoutStart, at: now),
                State(phase: .ending(recovered, claim), storedClaim: claim),
                [.armTimer(.ageLimit, after: 21597), .cancelTimers([.recoveryWait])] + saving
            ),
            row(
                "mirrored: asks the iPhone",
                settledAfterRecovery, .recoveredSessionMirrored(sessionID: sessionID),
                settledAfterRecovery, [.send(.statusRequest(workoutID: claim.workoutID, token: claim.token, isEndRequest: false))]
            ),
            row("a recovered session that ended meanwhile asks nothing", idle, .recoveredSessionMirrored(sessionID: sessionID), idle, []),
            row(
                "a recovered session saving a held finish asks nothing",
                State(phase: .ending(recovered, claim), storedClaim: claim), .recoveredSessionMirrored(sessionID: sessionID),
                State(phase: .ending(recovered, claim), storedClaim: claim), []
            ),
            row("a recovered session that was never claimed discards", idle, .sessionRecovered(sessionID: sessionID, startedAt: nil, at: now), idle, discarded),
            row(
                "no session came back: Health is checked before anything is answered",
                heldCommands([finish], in: waitArmed), .nothingRecovered,
                heldCommands([finish], in: waitArmed), [.checkForSave(claim, afterFailure: nil)]
            ),
            row(
                "the recovery wait passes with no session: the same",
                heldCommands([finish], in: waitArmed), .timerFired(.recoveryWait),
                heldCommands([finish], in: waitArmed), [.checkForSave(claim, afterFailure: nil)]
            ),
            row(
                "Health has the workout: it's reported saved, and a repeated finish gets the same answer",
                heldCommands([finish], in: waitArmed), .saveChecked(claim, afterFailure: nil, isSaved: true),
                remembering((claim, .saved)), [.clearStoredClaim] + acknowledged(.saved, claim) + [.cancelTimers([.recoveryWait])]
            ),
            row(
                "Health doesn't have it: held commands are answered",
                heldCommands([finish], in: waitArmed), .saveChecked(claim, afterFailure: nil, isSaved: false),
                remembering((claim, .failed), failure: .missingSession),
                [.clearStoredClaim, .cancelTimers([.recoveryWait])] + acknowledged(.failed, claim, failure: .missingSession)
            ),
            row(
                "a held discard with nothing saved is answered",
                heldCommands([discard], in: waitArmed), .saveChecked(claim, afterFailure: nil, isSaved: false),
                remembering((claim, .discarded)), [.clearStoredClaim, .cancelTimers([.recoveryWait])] + acknowledged(.discarded, claim)
            ),
            row(
                "Health can't be read: nothing is answered, and the claim is kept for the next command",
                heldCommands([finish], in: waitArmed), .saveChecked(claim, afterFailure: nil, isSaved: nil), kept, [.cancelTimers([.recoveryWait])]
            ),
            row(
                "an answer that comes after the session was recovered changes nothing",
                settledAfterRecovery, .saveChecked(claim, afterFailure: nil, isSaved: false), settledAfterRecovery, []
            ),
            row(
                "nor does one that comes while the recovered session saves",
                ending, .saveChecked(claim, afterFailure: nil, isSaved: false), ending, []
            ),
            row(
                "a new claim replaces a kept one that couldn't be checked",
                waitingWithKeptClaim, .received(.claim(
                    workoutID: otherWorkoutID, startedAt: workoutStart, token: otherToken, syncVersion: 1, sessionID: sessionID
                )),
                State(phase: .settingUp(claimed, otherClaim), storedClaim: otherClaim),
                [
                    .cancelTimers([.recoveryWait]), .cancelTimers([.claimDeadline, .readiness]), .storeClaim(otherClaim),
                    .setUp(sessionID: sessionID, startedAt: workoutStart, workoutID: otherWorkoutID, syncVersion: 1),
                ]
            ),
        ])
    }

    func testAgeLimit() {
        check([
            row(
                "past the age limit: discards",
                recording, .timerFired(.ageLimit), remembering((claim, .discarded)), discarded + acknowledged(.discarded, claim)
            ),
            row("an unclaimed session has nothing to report", waiting, .timerFired(.ageLimit), idle, discarded),
            row("cancelled once saving began", ending, .timerFired(.ageLimit), ending, []),
        ])
    }

    func testSessionFailure() {
        check([
            row("before the claim: the launch fails", waiting, .sessionFailed(at: endedAt), idle, discarded + [launchFailed(endedAt)]),
            row(
                "another workout interrupts recording",
                recording, .sessionFailed(at: endedAt, reason: .anotherWorkout),
                remembering((claim, .failed), failure: .anotherWorkout),
                discarded + acknowledged(.failed, claim, failure: .anotherWorkout)
            ),
            row(
                // They're answered at the next flush, against whatever session is current then.
                "while setting up: held commands outlive the session",
                heldCommands([finish], in: settingUp), .sessionFailed(at: endedAt),
                heldCommands([finish], in: remembering((claim, .failed), failure: .session)),
                discarded + acknowledged(.failed, claim, failure: .session)
            ),
            row("while saving: ignored", ending, .sessionFailed(at: endedAt), ending, []),
        ])
    }

    func testRestCanArriveBeforeClaimAndExpiresWithoutAnotherMessage() throws {
        var state = waiting
        let rest = WatchRestSnapshot(workoutID: claim.workoutID, interval: DateInterval(start: now, duration: 90))
        let data = try XCTUnwrap(WatchWorkoutMessage.rest(rest, updatedAt: now).encoded())
        let message = try WatchWorkoutMessage(data: data)
        XCTAssertFalse(message.isDurable)
        XCTAssertEqual(state.handle(.received(message)), [.armRestAlert(at: now.addingTimeInterval(90))])
        XCTAssertNil(state.rest)
        _ = state.handle(.received(.claim(
            workoutID: claim.workoutID, startedAt: workoutStart, token: claim.token, syncVersion: 1, sessionID: sessionID
        )))
        _ = state.handle(.setUpFinished(sessionID: sessionID, failure: nil))
        let remaining = try XCTUnwrap(state.rest?.countdown(at: now.addingTimeInterval(30.5)))
        XCTAssertEqual(remaining.seconds, 60)
        XCTAssertEqual(remaining.fraction, 59.5 / 90, accuracy: 0.0001)
        XCTAssertNil(state.rest?.countdown(at: now.addingTimeInterval(90)))
        XCTAssertEqual(state.screenPhase, .recording)
    }

    func testRestReplayCannotUndoReplacementOrClearAndNeverChangesFinish() {
        var state = recording
        func receive(_ start: Date?, revision: TimeInterval, workoutID: UUID? = nil) {
            let snapshot = WatchRestSnapshot(workoutID: workoutID ?? claim.workoutID,
                                             interval: start.map { DateInterval(start: $0, duration: 90) })
            _ = state.handle(.received(.rest(snapshot, updatedAt: now.addingTimeInterval(revision))))
        }
        receive(now, revision: 0)
        receive(now.addingTimeInterval(10), revision: 10)
        receive(now, revision: 0)
        receive(nil, revision: 50, workoutID: otherWorkoutID)
        XCTAssertEqual(state.rest?.countdown(at: now.addingTimeInterval(10))?.seconds, 90)
        receive(nil, revision: 11)
        receive(now, revision: 10)
        XCTAssertNil(state.rest?.countdown(at: now.addingTimeInterval(12)))
        receive(now, revision: 12)
        var withoutRest = recording
        XCTAssertEqual(state.handle(.received(.command(finish))), withoutRest.handle(.received(.command(finish))))
        XCTAssertNil(state.rest)
        receive(now, revision: 13)
        XCTAssertNil(state.rest)
    }

    // MARK: Rest alert

    /// Seconds after `now`: a rest message sent at `sentAt`, for a rest that ends at `end` or is cleared.
    private func rest(until end: TimeInterval?, sentAt: TimeInterval, workoutID: UUID? = nil) -> WatchWorkoutEvent {
        let interval = end.map { DateInterval(start: now, end: now.addingTimeInterval($0)) }
        let snapshot = WatchRestSnapshot(workoutID: workoutID ?? claim.workoutID, interval: interval)
        return .received(.rest(snapshot, updatedAt: now.addingTimeInterval(sentAt)))
    }

    private func due(_ seconds: TimeInterval) -> WatchWorkoutEvent { .restAlertDue(at: now.addingTimeInterval(seconds)) }

    /// How many times the wrist buzzes.
    private func alerts(_ events: [WatchWorkoutEvent], from start: State? = nil) -> Int {
        var state = start ?? recording
        return events.flatMap { state.handle($0) }.count { $0 == .playRestAlert }
    }

    func testRestAlertPlaysOnceWhenRestEnds() {
        XCTAssertEqual(alerts([rest(until: 90, sentAt: 0), due(90)]), 1)
        // The iPhone clears a rest as it ends; its message can land on either side of the Watch's own alert.
        XCTAssertEqual(alerts([rest(until: 90, sentAt: 0), due(90), rest(until: nil, sentAt: 90.1)]), 1)
        XCTAssertEqual(alerts([rest(until: 90, sentAt: 0), rest(until: nil, sentAt: 90.1), due(90)]), 1)
    }

    func testRestAlertFollowsChangesToTheRest() {
        XCTAssertEqual(alerts([rest(until: 90, sentAt: 0), rest(until: nil, sentAt: 40), due(90)]), 0, "skipped")
        XCTAssertEqual(alerts([rest(until: 90, sentAt: 0), rest(until: 105, sentAt: 40), due(90)]), 0, "extended")
        XCTAssertEqual(alerts([rest(until: 90, sentAt: 0), rest(until: 105, sentAt: 40), due(105)]), 1, "extended")
        XCTAssertEqual(
            alerts([rest(until: 90, sentAt: 0), rest(until: nil, sentAt: 40), rest(until: 90, sentAt: 42), due(90)]), 1,
            "skip undone"
        )
    }

    func testRestAlertStaysSilentWhenItDoesNotApply() {
        XCTAssertEqual(alerts([rest(until: 90, sentAt: 0), due(300)]), 0, "the Watch app was held up")
        XCTAssertEqual(
            alerts([rest(until: 90, sentAt: 0), rest(until: nil, sentAt: 90.1), due(300)]), 0, "held up, iPhone's clear first"
        )
        XCTAssertEqual(
            alerts([rest(until: 90, sentAt: 0), .received(.command(finish)), due(90)]), 0, "workout already finished"
        )
        XCTAssertEqual(alerts([rest(until: 90, sentAt: 0, workoutID: otherWorkoutID), due(90)]), 0, "another workout")
        XCTAssertEqual(alerts([rest(until: 90, sentAt: 0), due(90)], from: waiting), 0, "not recording yet")
    }

    func testHeartRate() {
        func recording(heartRate: Int?, sentAt: Date) -> State {
            var session = claimed
            session.heartRate = heartRate
            return State(phase: .recording(session, claim), storedClaim: claim, lastHeartRateSentAt: sentAt)
        }
        func sent(_ beatsPerMinute: Int, measuredAt: Date) -> [WatchWorkoutEffect] {
            [.send(.heartRate(workoutID: claim.workoutID, beatsPerMinute: beatsPerMinute, measuredAt: measuredAt))]
        }
        var waitingWithHeartRate = launched
        waitingWithHeartRate.heartRate = 120
        check([
            row(
                "shown and sent",
                self.recording, .heartRateCollected(beatsPerMinute: 128, measuredAt: endedAt, at: now),
                recording(heartRate: 128, sentAt: now), sent(128, measuredAt: endedAt)
            ),
            row(
                "sent at most every 5 s",
                recording(heartRate: 128, sentAt: now.addingTimeInterval(-4)), .heartRateCollected(beatsPerMinute: 130, measuredAt: nil, at: now),
                recording(heartRate: 130, sentAt: now.addingTimeInterval(-4)), []
            ),
            row(
                "sent again after 5 s, measured now when HealthKit gives no time",
                recording(heartRate: 128, sentAt: now.addingTimeInterval(-5)), .heartRateCollected(beatsPerMinute: 131, measuredAt: nil, at: now),
                recording(heartRate: 131, sentAt: now), sent(131, measuredAt: now)
            ),
            row(
                "not sent before the claim",
                waiting, .heartRateCollected(beatsPerMinute: 120, measuredAt: nil, at: now), State(phase: .waitingForClaim(waitingWithHeartRate)), []
            ),
            row("ignored with no session", idle, .heartRateCollected(beatsPerMinute: 120, measuredAt: nil, at: now), idle, []),
        ])
    }

    /// What `WatchWorkoutView` reads.
    func testScreen() {
        var withHeartRate = claimed
        withHeartRate.heartRate = 140
        let cases: [(State, State.ScreenPhase, Date?, Int?)] = [
            (idle, .idle, nil, nil),
            (waiting, .waitingForClaim, now, nil),
            (settingUp, .recording, workoutStart, nil),
            (State(phase: .recording(withHeartRate, claim)), .recording, workoutStart, 140),
            (ending, .ending, workoutStart, nil),
            (State(phase: .iPhoneRecording), .recordingOnIPhone, nil, nil),
        ]
        for (state, phase, startDate, heartRate) in cases {
            XCTAssertEqual(state.screenPhase, phase)
            XCTAssertEqual(state.startDate, startDate, "\(phase)")
            XCTAssertEqual(state.heartRate, heartRate, "\(phase)")
        }
        XCTAssertEqual([idle, waiting, settingUp, recording, ending].map(\.isSavingOrSettingUp), [false, false, true, false, true])
    }

    /// 21 claims, each sorting before the one remembered ahead of it, so the oldest is the largest key.
    private var claimsSortingBackwards: [WatchClaim] {
        (0...20).map { index in
            WatchClaim(workoutID: UUID(uuidString: String(format: "%08X-0000-4000-8000-000000000000", 100 - index))!, token: claim.token)
        }
    }

    func testOutcomeMemoryForgetsTheOldestFirst() {
        let claims = claimsSortingBackwards
        var memory = WatchOutcomeMemory()
        for claim in claims {
            memory.remember(.saved, for: claim)
        }
        XCTAssertNil(memory.entry(for: claims[0]))
        XCTAssertEqual(memory.entry(for: claims[1])?.outcome, .saved)
        XCTAssertEqual(memory.entry(for: claims[claims.count - 1])?.outcome, .saved, "the newest is kept")
    }

    func testOutcomeMemoryKeepsItsOrderAcrossLaunches() throws {
        let suiteName = "WatchWorkoutStateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = WatchWorkoutStore(defaults: defaults)
        let claims = claimsSortingBackwards
        var memory = WatchOutcomeMemory()
        for claim in claims.dropLast() {
            memory.remember(.saved, for: claim)
        }
        store.store(memory)

        var relaunched = store.loadState().outcomes
        relaunched.remember(.discarded, for: claims[claims.count - 1])

        XCTAssertNil(relaunched.entry(for: claims[0]))
        XCTAssertEqual(relaunched.entry(for: claims[claims.count - 1])?.outcome, .discarded, "the newest is kept")
    }

    func testStoreKeepsTheClaimAndOutcomesAcrossLaunches() throws {
        let suiteName = "WatchWorkoutStateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = WatchWorkoutStore(defaults: defaults)
        XCTAssertEqual(store.loadState(), State(storedClaim: nil, outcomes: WatchOutcomeMemory()))

        store.store(claim)
        store.store(remembering((claim, .saved)).outcomes)
        XCTAssertEqual(store.loadState(), remembering((claim, .saved), in: kept))

        store.store(nil as WatchClaim?)
        XCTAssertNil(store.loadState().storedClaim)
    }

    func testRetryAfterRelaunchPreservesTheFailureStageAndOlderAnswers() throws {
        let suiteName = "WatchWorkoutStateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = WatchWorkoutStore(defaults: defaults)
        // Watch builds before failure diagnostics kept only the claim and outcome.
        let old = #"""
        {"entries":[
          {"claim":{"workoutID":"\#(otherWorkoutID)","token":"\#(claim.token)"},"outcome":"saved"},
          {"claim":{"workoutID":"\#(claim.workoutID)","token":"\#(otherToken)"},"outcome":"failed"}
        ]}
        """#
        defaults.set(Data(old.utf8), forKey: "Baros.Watch.recentOutcomes")
        var state = settingUp
        state.outcomes = store.loadState().outcomes
        _ = state.handle(.setUpFinished(sessionID: sessionID, failure: .addMetadata))
        store.store(state.outcomes)

        var restored = store.loadState()
        let saved = WatchClaim(workoutID: otherWorkoutID, token: claim.token)
        let failed = WatchClaim(workoutID: claim.workoutID, token: otherToken)
        let answers: [(WatchClaim, AppleHealthWatchOutcome, AppleHealthWatchFailure?)] = [
            (saved, .saved, nil), (failed, .failed, nil), (claim, .failed, .addMetadata),
        ]
        for (attempt, outcome, failure) in answers {
            let command = AppleHealthWatchCommand.finish(workoutID: attempt.workoutID, token: attempt.token, endedAt: endedAt)
            let effects = restored.handle(.received(.command(command)))
            let reply = WatchWorkoutMessage.acknowledged(workoutID: attempt.workoutID, token: attempt.token,
                                                         outcome: outcome, failure: failure)
            XCTAssertTrue(effects.contains(.send(reply)), "\(attempt)")
        }
    }

    private func heldCommands(_ commands: [AppleHealthWatchCommand], in state: State) -> State {
        var state = state
        state.heldCommands = commands
        return state
    }
}

private extension WatchWorkoutState {
    init(
        phase: Phase,
        storedClaim: WatchClaim? = nil,
        recovery: Recovery = .settled,
        lastHeartRateSentAt: Date = .distantPast
    ) {
        self.init(storedClaim: storedClaim, outcomes: WatchOutcomeMemory())
        self.phase = phase
        self.recovery = recovery
        self.lastHeartRateSentAt = lastHeartRateSentAt
    }
}
