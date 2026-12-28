import Foundation
import XCTest
@testable import BarosCore

/// The iPhone's launch handshake (ADR 0005, "Watch writer"), one row per behavior.
final class WatchLaunchHandshakeTests: XCTestCase {
    private typealias Handshake = WatchLaunchHandshake

    private let requestedAt = Date(timeIntervalSince1970: 1_800_000_000)
    private let sessionID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    private let otherSessionID = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    private let mirror = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!
    private let otherMirror = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
    private let workoutID = UUID(uuidString: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")!
    private let token = UUID(uuidString: "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB")!

    private func after(_ seconds: TimeInterval) -> Date { requestedAt.addingTimeInterval(seconds) }

    // MARK: States

    private var idle: Handshake { Handshake() }
    private var launching: Handshake { Handshake(phase: .launching(.init(requestedAt: requestedAt))) }
    private var mirrored: Handshake { Handshake(phase: .launching(.init(requestedAt: requestedAt, mirror: mirror))) }
    private var ready: Handshake { Handshake(phase: .ready(.init(sessionID: sessionID, mirror: mirror))) }
    private var claimMessage: WatchWorkoutMessage {
        .claim(workoutID: workoutID, startedAt: after(-3), token: token, syncVersion: 7, sessionID: sessionID)
    }
    private var claimed: Handshake {
        Handshake(lastClaim: .init(workoutID: workoutID, sessionID: sessionID, message: claimMessage))
    }
    /// The iPhone gave up on the launch requested at `requestedAt` and records the workout itself.
    private var fellBack: Handshake { Handshake(fellBackLaunchRequestedAt: requestedAt) }

    // MARK: Events and effects that recur

    private func readiness(startedAfter seconds: TimeInterval, over mirror: Handshake.MirrorID?, at receipt: Date? = nil) -> WatchLaunchEvent {
        .received(.readyForClaim(sessionID: sessionID, sessionStartedAt: after(seconds)), over: mirror, at: receipt ?? after(max(0, seconds) + 2))
    }

    private func decline(isIPhoneRecording: Bool, over mirror: Handshake.MirrorID?) -> [WatchLaunchEffect] {
        [.sendNow(.declineClaim(sessionID: sessionID, isIPhoneRecording: isIPhoneRecording), over: mirror)]
    }

    private var readyEffects: [WatchLaunchEffect] { [.cancelTimeout, .storeUnresolvedLaunch(nil), .finished(.ready)] }

    private func failed(_ failure: AppleHealthWatchLaunchFailure) -> [WatchLaunchEffect] {
        [.cancelTimeout, .storeUnresolvedLaunch(nil), .finished(.failed(failure))]
    }

    // MARK: Table

    private struct Row {
        let name: String
        let state: Handshake
        let event: WatchLaunchEvent
        let expected: Handshake
        let effects: [WatchLaunchEffect]
        let line: UInt
    }

    private func row(
        _ name: String,
        _ state: Handshake,
        _ event: WatchLaunchEvent,
        _ expected: Handshake,
        _ effects: [WatchLaunchEffect],
        line: UInt = #line
    ) -> Row {
        Row(name: name, state: state, event: event, expected: expected, effects: effects, line: line)
    }

    private func check(_ rows: [Row]) {
        for row in rows {
            var state = row.state
            let effects = state.handle(row.event)
            XCTAssertEqual(state, row.expected, row.name, line: row.line)
            XCTAssertEqual(effects, row.effects, row.name, line: row.line)
        }
    }

    // MARK: Behaviors

    func testActivationUsesTheOriginalLaunchBudgetAndOnlyNewMirrors() {
        var state = idle
        XCTAssertEqual(state.handle(.launchRequested(at: requestedAt, unresolvedSince: nil, availability: .activating)),
                       [.armTimeout(requestedAt: requestedAt, after: 2)])
        XCTAssertEqual(state.handle(.mirrorAdopted(otherMirror)), [])
        let launch = after(0.5)
        XCTAssertEqual(state.handle(.activationChanged(.available, at: launch)), [
            .storeUnresolvedLaunch(launch), .startWatchApp(requestedAt: launch), .armTimeout(requestedAt: launch, after: 89.5),
        ])
        XCTAssertEqual(state.handle(.activationChanged(.available, at: after(1))), [])
        XCTAssertEqual(state.handle(.timedOut(requestedAt: requestedAt, at: after(2))), [])
        XCTAssertEqual(state.handle(readiness(startedAfter: 1, over: otherMirror)), decline(isIPhoneRecording: false, over: otherMirror))
        XCTAssertEqual(state.handle(.mirrorAdopted(mirror)), [])
        var delayed = state
        XCTAssertEqual(state.handle(readiness(startedAfter: 1, over: mirror)), readyEffects)
        XCTAssertEqual(delayed.handle(readiness(startedAfter: 89, over: mirror, at: after(90))),
                       decline(isIPhoneRecording: true, over: mirror) + failed(.timedOut))
    }

    func testSkippingBeforeLaunchNeverQuarantinesOrStartsALateWatch() {
        let cases: [(WatchLaunchEvent, AppleHealthWatchLaunchFailure)] = [
            (.activationChanged(.unavailable, at: after(0.5)), .watchUnavailable),
            (.activationChanged(.activationFailed, at: after(0.5)), .activationFailed),
            (.activationChanged(.available, at: after(2)), .activationTimedOut),
            (.timedOut(requestedAt: requestedAt, at: after(2)), .activationTimedOut),
            (.cancelled(at: after(0.5)), .workoutEnded),
        ]
        for (event, failure) in cases {
            var state = Handshake(phase: .activating(since: requestedAt))
            XCTAssertEqual(state.handle(event), [.cancelTimeout, .finished(.failed(failure))], "\(event)")
            XCTAssertEqual(state, idle)
            XCTAssertEqual(state.handle(.activationChanged(.available, at: after(3))), [])
        }
    }

    func testLaunch() {
        check([
            row(
                "a launch is stored before HealthKit is asked, then waits for readiness",
                idle, .launchRequested(at: requestedAt, unresolvedSince: nil),
                launching,
                [.storeUnresolvedLaunch(requestedAt), .startWatchApp(requestedAt: requestedAt), .armTimeout(requestedAt: requestedAt, after: 90)]
            ),
            row(
                "a new launch forgets the launch the iPhone fell back from",
                fellBack, .launchRequested(at: after(600), unresolvedSince: nil),
                Handshake(phase: .launching(.init(requestedAt: after(600)))),
                [.storeUnresolvedLaunch(after(600)), .startWatchApp(requestedAt: after(600)), .armTimeout(requestedAt: after(600), after: 90)]
            ),
            row(
                "an earlier launch abandoned with no session blocks launches for 5 minutes",
                idle, .launchRequested(at: requestedAt, unresolvedSince: after(-299)),
                idle, [.finished(.failed(.earlierLaunchUnresolved))]
            ),
            row(
                "after 5 minutes it no longer blocks",
                idle, .launchRequested(at: requestedAt, unresolvedSince: after(-300)),
                launching,
                [.storeUnresolvedLaunch(requestedAt), .startWatchApp(requestedAt: requestedAt), .armTimeout(requestedAt: requestedAt, after: 90)]
            ),
            row(
                "a second launch while one waits is refused",
                launching, .launchRequested(at: after(1), unresolvedSince: nil),
                launching, [.finished(.failed(.earlierLaunchUnresolved))]
            ),
            row("the launch's mirror is adopted", launching, .mirrorAdopted(mirror), mirrored, []),
            row("a mirror adopted while not launching isn't the launch's", idle, .mirrorAdopted(mirror), idle, []),
            row("the launch's mirror ended", mirrored, .mirrorEnded(mirror), launching, []),
            row("another mirror ended", mirrored, .mirrorEnded(otherMirror), mirrored, []),
            row("the ready session's mirror ended: no claim can reach it", ready, .mirrorEnded(mirror), idle, []),
        ])
    }

    /// #553: waking the Watch app took longer than the iPhone waited, so the iPhone recorded the workout
    /// and the Watch showed its idle screen.
    func testAWatchReadyAMinuteAfterTheRequestIsStillClaimed() {
        var handshake = Handshake()
        let effects = handshake.handle(.launchRequested(at: requestedAt, unresolvedSince: nil))
        let timeout = effects.compactMap { if case let .armTimeout(_, delay) = $0 { delay } else { nil } }.first
        XCTAssertGreaterThan(try XCTUnwrap(timeout), 60, "The iPhone still waits a minute after the request")

        XCTAssertEqual(handshake.handle(.mirrorAdopted(mirror)), [])
        XCTAssertEqual(handshake.handle(readiness(startedAfter: 58, over: mirror)), readyEffects)
        XCTAssertEqual(
            handshake.handle(.claimRequested(workoutID: workoutID, startedAt: after(-3), token: token, syncVersion: 7)),
            [.sendNow(claimMessage, over: mirror)]
        )
    }

    func testReadiness() {
        check([
            row("this launch's session, over its mirror: ready", mirrored, readiness(startedAfter: 30, over: mirror), ready, readyEffects),
            row(
                "started up to 5 s before the request (clock difference): this launch's",
                mirrored, readiness(startedAfter: -5, over: mirror), ready, readyEffects
            ),
            row(
                "started earlier: an earlier launch's, declined",
                mirrored, readiness(startedAfter: -6, over: mirror), mirrored, decline(isIPhoneRecording: false, over: mirror)
            ),
            row(
                "over WatchConnectivity: waits for the repeat over the mirror",
                mirrored, readiness(startedAfter: 30, over: nil), mirrored, []
            ),
            row(
                "over a mirror from before this launch: declined",
                mirrored, readiness(startedAfter: 30, over: otherMirror), mirrored, decline(isIPhoneRecording: false, over: otherMirror)
            ),
            row(
                "before this launch's mirror arrived: declined",
                launching, readiness(startedAfter: 30, over: mirror), launching, decline(isIPhoneRecording: false, over: mirror)
            ),
            row("the ready session repeats: ignored", ready, readiness(startedAfter: 30, over: mirror), ready, []),
            row(
                "another session while one is ready: declined",
                ready, .received(.readyForClaim(sessionID: otherSessionID, sessionStartedAt: after(30)), over: otherMirror, at: after(32)),
                ready, [.sendNow(.declineClaim(sessionID: otherSessionID, isIPhoneRecording: false), over: otherMirror)]
            ),
            row(
                "the claimed session repeats: the claim was lost, so it's sent again",
                claimed, readiness(startedAfter: 30, over: mirror), claimed, [.sendNow(claimMessage, over: mirror)]
            ),
            row(
                "no launch waiting: declined",
                idle, readiness(startedAfter: 30, over: mirror), idle, decline(isIPhoneRecording: false, over: mirror)
            ),
        ])
    }

    /// #553: the Watch says the iPhone records instead of showing its idle screen.
    func testALateSessionFromTheLaunchTheIPhoneGaveUpOnIsToldTheIPhoneRecords() {
        check([
            row(
                "from that launch, after the iPhone gave up",
                fellBack, readiness(startedAfter: 95, over: mirror), fellBack, decline(isIPhoneRecording: true, over: mirror)
            ),
            row(
                "over WatchConnectivity too, since it may never mirror",
                fellBack, readiness(startedAfter: 95, over: nil), fellBack, decline(isIPhoneRecording: true, over: nil)
            ),
            row(
                "from an earlier launch: no workout of its own",
                fellBack, readiness(startedAfter: -6, over: mirror), fellBack, decline(isIPhoneRecording: false, over: mirror)
            ),
        ])
    }

    func testTimeoutAndCancel() {
        let abandonedAt = after(90)
        func abandon(isIPhoneRecording: Bool, over mirror: Handshake.MirrorID?) -> WatchLaunchEffect {
            .sendNow(.abandonLaunch(requestedAt: requestedAt, abandonedAt: abandonedAt, isIPhoneRecording: isIPhoneRecording), over: mirror)
        }
        check([
            row(
                "readiness queued before the Watch discarded its session arrives before mirror end",
                mirrored, readiness(startedAfter: 1, over: mirror, at: after(48)), fellBack,
                decline(isIPhoneRecording: true, over: mirror) + failed(.timedOut)
            ),
            row(
                "readiness with no safe delivery margin falls back before the Watch discards",
                mirrored, readiness(startedAfter: 1, over: mirror, at: after(36)), fellBack,
                decline(isIPhoneRecording: true, over: mirror) + failed(.timedOut)
            ),
            row(
                "a fresh session after the launch deadline cannot beat a delayed timer",
                mirrored, readiness(startedAfter: 89, over: mirror, at: abandonedAt), fellBack,
                decline(isIPhoneRecording: true, over: mirror) + failed(.timedOut)
            ),
            row(
                "timed out with no session: the iPhone records, and launches wait out the quarantine",
                launching, .timedOut(requestedAt: requestedAt, at: abandonedAt),
                fellBack,
                [.cancelTimeout, abandon(isIPhoneRecording: true, over: nil), .storeUnresolvedLaunch(abandonedAt), .finished(.failed(.timedOut))]
            ),
            row(
                "timed out after the mirror arrived: its session was told to end, so no quarantine",
                mirrored, .timedOut(requestedAt: requestedAt, at: abandonedAt),
                fellBack,
                [.cancelTimeout, abandon(isIPhoneRecording: true, over: mirror), .storeUnresolvedLaunch(nil), .finished(.failed(.timedOut))]
            ),
            row(
                "a timeout for another launch is ignored",
                launching, .timedOut(requestedAt: after(-1), at: abandonedAt), launching, []
            ),
            row("a timeout once ready is ignored", ready, .timedOut(requestedAt: requestedAt, at: abandonedAt), ready, []),
            row(
                "the workout ended: the Watch isn't told the iPhone records",
                mirrored, .cancelled(at: abandonedAt),
                idle,
                [.cancelTimeout, abandon(isIPhoneRecording: false, over: mirror), .storeUnresolvedLaunch(nil), .finished(.failed(.workoutEnded))]
            ),
            row("a cancel with no launch waiting does nothing", ready, .cancelled(at: abandonedAt), ready, []),
        ])
    }

    func testLaunchFailure() {
        check([
            row("startWatchApp threw: no session can follow", launching, .watchAppLaunchFailed(requestedAt: requestedAt), idle, failed(.launchFailed)),
            row("a throw for another launch is ignored", launching, .watchAppLaunchFailed(requestedAt: after(-1)), launching, []),
            row(
                "the Watch couldn't start a session for this launch",
                mirrored, .received(.launchFailed(attemptedAt: after(-5)), over: nil, at: after(1)), idle, failed(.launchFailed)
            ),
            row(
                "a failure from before this launch is ignored",
                mirrored, .received(.launchFailed(attemptedAt: after(-6)), over: nil, at: after(1)), mirrored, []
            ),
            row("a failure once ready is ignored", ready, .received(.launchFailed(attemptedAt: after(1)), over: nil, at: after(2)), ready, []),
        ])
    }

    func testClaim() {
        check([
            row(
                "the claim goes to the ready session over its mirror",
                ready, .claimRequested(workoutID: workoutID, startedAt: after(-3), token: token, syncVersion: 7),
                claimed, [.sendNow(claimMessage, over: mirror)]
            ),
            row(
                "no ready session: nothing is sent",
                launching, .claimRequested(workoutID: workoutID, startedAt: after(-3), token: token, syncVersion: 7),
                launching, []
            ),
            row("a command for the workout stops claim resends", claimed, .commandSent(workoutID: workoutID), idle, []),
            row("a command for another workout doesn't", claimed, .commandSent(workoutID: token), claimed, []),
        ])
    }
}

extension WatchLaunchHandshake {
    init(phase: Phase = .idle, lastClaim: SentClaim? = nil, fellBackLaunchRequestedAt: Date? = nil) {
        self.init()
        self.phase = phase
        self.lastClaim = lastClaim
        self.fellBackLaunchRequestedAt = fellBackLaunchRequestedAt
    }
}
