import Foundation

/// The iPhone's side of the Watch launch handshake (ADR 0005, "Watch writer"). `handle(_:)` takes what
/// happened and returns what `WatchWorkoutLink` should do. It never waits or reads the clock, so the launch
/// timeout is an effect that comes back as `.timedOut`.
///
/// A claim goes only to a session this launch started, over the mirror adopted while it waited. Every
/// other session is declined, so a Watch the iPhone gave up on can never save.
public struct WatchLaunchHandshake: Equatable, Sendable {
    /// Names a mirrored session the link adopted. Messages that come over WatchConnectivity have none.
    public typealias MirrorID = UUID

    struct Launch: Equatable, Sendable {
        let requestedAt: Date
        var timeout: TimeInterval = WatchLaunchHandshake.launchTimeout
        /// The mirrored session adopted while this launch waited, if any.
        var mirror: MirrorID?
    }

    struct ReadySession: Equatable, Sendable {
        let sessionID: UUID
        let mirror: MirrorID
    }

    struct SentClaim: Equatable, Sendable {
        let workoutID: UUID
        let sessionID: UUID
        let message: WatchWorkoutMessage
    }

    enum Phase: Equatable, Sendable {
        case idle
        case activating(since: Date)
        case launching(Launch)
        /// This launch's session reported ready; the claim goes to exactly it.
        case ready(ReadySession)
    }

    /// How long the iPhone waits for the Watch to report ready before recording the workout itself. Waking
    /// a Watch app took over 20 s on a real Watch (#553). A Watch left at home fails the launch quickly
    /// instead, and nothing else in Health waits on this.
    static let launchTimeout: TimeInterval = 90
    /// Give a cold WCSession a short part of the launch budget to report pairing and installation.
    static let activationTimeout: TimeInterval = 2
    /// Well past the Watch's 45 s claim deadline. Apple doesn't bound how late a launch can arrive, so a
    /// launch delayed past this could still be mistaken for the next one (see #464).
    static let abandonedLaunchQuarantine: TimeInterval = 5 * 60
    /// Allows for clock differences between iPhone and Watch.
    static let clockTolerance: TimeInterval = 5
    /// The 90 seconds cover waking the app. Once the Watch starts its session it has its own deadline.
    /// Leave room for both clock skew and delivery of the claim back to the Watch.
    private static let claimDeliveryMargin: TimeInterval = 5

    var phase: Phase = .idle
    /// The Watch repeats readiness until a claim arrives, so readiness from the claimed session means the
    /// claim was lost: it's sent again (the Watch binds a claim only once).
    var lastClaim: SentClaim?
    /// When the launch the iPhone last gave up on was requested. The iPhone records that workout itself, so
    /// a session from that launch that reports ready late is told so, and its screen says so.
    var fellBackLaunchRequestedAt: Date?

    public init() {}

    public mutating func handle(_ event: WatchLaunchEvent) -> [WatchLaunchEffect] {
        switch event {
        case let .launchRequested(requestedAt, unresolvedSince, availability):
            // A launch abandoned with no session may still produce one, and a new launch couldn't tell whose
            // readiness it is: the iPhone records this workout itself.
            if let unresolvedSince, requestedAt.timeIntervalSince(unresolvedSince) < Self.abandonedLaunchQuarantine {
                return [.finished(.failed(.earlierLaunchUnresolved))]
            }
            guard phase == .idle else { return [.finished(.failed(.earlierLaunchUnresolved))] }
            if let reason = availability.skipReason { return [.finished(.failed(reason))] }
            if availability == .activating {
                phase = .activating(since: requestedAt)
                return [.armTimeout(requestedAt: requestedAt, after: Self.activationTimeout)]
            }
            return launch(at: requestedAt, timeout: Self.launchTimeout)

        case let .activationChanged(availability, now):
            guard case let .activating(since) = phase, availability != .activating else { return [] }
            let elapsed = max(0, now.timeIntervalSince(since))
            guard elapsed < Self.activationTimeout else { return skip(.activationTimedOut) }
            if let reason = availability.skipReason { return skip(reason) }
            return launch(at: now, timeout: Self.launchTimeout - elapsed)

        case let .watchAppLaunchFailed(requestedAt):
            // A definite failure (for example, the Watch is out of range): no session can follow.
            guard case let .launching(launch) = phase, launch.requestedAt == requestedAt else { return [] }
            return fail(.launchFailed)

        case let .mirrorAdopted(mirror):
            guard case var .launching(launch) = phase else { return [] }
            launch.mirror = mirror
            phase = .launching(launch)
            return []

        case let .mirrorEnded(mirror):
            switch phase {
            case var .launching(launch) where launch.mirror == mirror:
                launch.mirror = nil
                phase = .launching(launch)
            case let .ready(ready) where ready.mirror == mirror:
                phase = .idle
            default:
                break
            }
            return []

        case let .received(message, mirror, receivedAt):
            return receive(message, over: mirror, at: receivedAt)

        case let .timedOut(requestedAt, abandonedAt):
            if case .activating(since: requestedAt) = phase { return skip(.activationTimedOut) }
            guard case let .launching(launch) = phase, launch.requestedAt == requestedAt else { return [] }
            fellBackLaunchRequestedAt = launch.requestedAt
            return abandon(launch, at: abandonedAt, result: .timedOut)

        case let .cancelled(cancelledAt):
            if case .activating = phase { return skip(.workoutEnded) }
            guard case let .launching(launch) = phase else { return [] }
            return abandon(launch, at: cancelledAt, result: .workoutEnded)

        case let .claimRequested(workoutID, startedAt, token, syncVersion):
            guard case let .ready(ready) = phase else { return [] }
            phase = .idle
            let claim = WatchWorkoutMessage.claim(
                workoutID: workoutID, startedAt: startedAt, token: token, syncVersion: syncVersion, sessionID: ready.sessionID
            )
            lastClaim = SentClaim(workoutID: workoutID, sessionID: ready.sessionID, message: claim)
            return [.sendNow(claim, over: ready.mirror)]

        case let .commandSent(workoutID):
            if lastClaim?.workoutID == workoutID { lastClaim = nil }
            return []
        }
    }

    private mutating func launch(at requestedAt: Date, timeout: TimeInterval) -> [WatchLaunchEffect] {
        phase = .launching(Launch(requestedAt: requestedAt, timeout: timeout))
        fellBackLaunchRequestedAt = nil
        // Persist only actual HealthKit requests. The timeout replaces any activation timer.
        return [
            .storeUnresolvedLaunch(requestedAt),
            .startWatchApp(requestedAt: requestedAt),
            .armTimeout(requestedAt: requestedAt, after: timeout),
        ]
    }

    /// No HealthKit request went out, so there's nothing to abandon or quarantine.
    private mutating func skip(_ reason: AppleHealthWatchLaunchFailure) -> [WatchLaunchEffect] {
        phase = .idle
        return [.cancelTimeout, .finished(.failed(reason))]
    }

    private mutating func receive(_ message: WatchWorkoutMessage, over mirror: MirrorID?, at receivedAt: Date) -> [WatchLaunchEffect] {
        switch message {
        case let .launchFailed(attemptedAt):
            // The Watch couldn't start a session for this launch: record on the iPhone now.
            guard case let .launching(launch) = phase, isFrom(launch.requestedAt, attemptedAt) else { return [] }
            return fail(.launchFailed)

        case let .readyForClaim(sessionID, sessionStartedAt):
            // The Watch repeats readiness every second until it's claimed.
            if case let .ready(ready) = phase, ready.sessionID == sessionID { return [] }
            if let lastClaim, lastClaim.sessionID == sessionID { return [.sendNow(lastClaim.message, over: mirror)] }
            // Only a session started by this launch counts, and the claim goes only over the mirror adopted
            // during it: a mirror from a launch already given up on is declined, even if its start looks recent.
            if case let .launching(launch) = phase, isFrom(launch.requestedAt, sessionStartedAt) {
                // Over WatchConnectivity: wait for the repeat over this launch's mirror.
                guard let mirror else { return [] }
                if mirror == launch.mirror {
                    let age = receivedAt.timeIntervalSince(sessionStartedAt)
                    let cutoff = WatchWorkoutState.claimDeadline - Self.clockTolerance - Self.claimDeliveryMargin
                    guard age < cutoff, receivedAt.timeIntervalSince(launch.requestedAt) < launch.timeout else {
                        fellBackLaunchRequestedAt = launch.requestedAt
                        let decline = WatchWorkoutMessage.declineClaim(sessionID: sessionID, isIPhoneRecording: true)
                        return [.sendNow(decline, over: mirror)] + fail(.timedOut)
                    }
                    phase = .ready(ReadySession(sessionID: sessionID, mirror: mirror))
                    return [.cancelTimeout, .storeUnresolvedLaunch(nil), .finished(.ready)]
                }
            }
            // Anything else is declined, over every channel, since a session that never mirrored only hears
            // WatchConnectivity. A late session from the launch the iPhone gave up on is told the iPhone
            // records, so the Watch doesn't show its idle screen during the workout (#553).
            let isIPhoneRecording = fellBackLaunchRequestedAt.map { isFrom($0, sessionStartedAt) } ?? false
            return [.sendNow(.declineClaim(sessionID: sessionID, isIPhoneRecording: isIPhoneRecording), over: mirror)]

        case .declineClaim, .abandonLaunch, .claim, .command, .continueRecording, .acknowledged, .statusRequest,
             .heartRate, .rest:
            return []
        }
    }

    /// No more sessions can follow this launch. Clear the quarantine before completing it.
    private mutating func fail(_ failure: AppleHealthWatchLaunchFailure) -> [WatchLaunchEffect] {
        phase = .idle
        return [.cancelTimeout, .storeUnresolvedLaunch(nil), .finished(.failed(failure))]
    }

    /// Stops waiting and tells this launch's session, if it exists, to end.
    private mutating func abandon(
        _ launch: Launch,
        at abandonedAt: Date,
        result: AppleHealthWatchLaunchFailure
    ) -> [WatchLaunchEffect] {
        phase = .idle
        let message = WatchWorkoutMessage.abandonLaunch(
            requestedAt: launch.requestedAt, abandonedAt: abandonedAt, isIPhoneRecording: result == .timedOut
        )
        return [
            .cancelTimeout,
            .sendNow(message, over: launch.mirror),
            // A session that already mirrored was just told to end, and no later one can follow. With no
            // session yet, quarantine from now, so a late one has time to discard itself.
            .storeUnresolvedLaunch(launch.mirror == nil ? abandonedAt : nil),
            .finished(.failed(result)),
        ]
    }

    private func isFrom(_ requestedAt: Date, _ date: Date) -> Bool {
        date >= requestedAt.addingTimeInterval(-Self.clockTolerance)
    }
}

public enum WatchLaunchEvent: Equatable, Sendable {
    /// The reconciler asked for a launch. `unresolvedSince` is the stored time of a launch abandoned with no
    /// session, if any.
    case launchRequested(at: Date, unresolvedSince: Date?, availability: AppleHealthWatchAvailability = .available)
    case activationChanged(AppleHealthWatchAvailability, at: Date)
    /// `startWatchApp` threw.
    case watchAppLaunchFailed(requestedAt: Date)
    case mirrorAdopted(WatchLaunchHandshake.MirrorID)
    case mirrorEnded(WatchLaunchHandshake.MirrorID)
    /// A message from the Watch, over a mirrored session or (with `nil`) WatchConnectivity.
    case received(WatchWorkoutMessage, over: WatchLaunchHandshake.MirrorID?, at: Date)
    case timedOut(requestedAt: Date, at: Date)
    /// The workout ended, or a local-data reset began, while the launch waited.
    case cancelled(at: Date)
    /// The ledger names the Watch as the writer; the claim may leave.
    case claimRequested(workoutID: UUID, startedAt: Date, token: UUID, syncVersion: Int64)
    /// A durable command went out for this workout, so its claim no longer needs resending.
    case commandSent(workoutID: UUID)
}

public enum WatchLaunchEffect: Equatable, Sendable {
    case startWatchApp(requestedAt: Date)
    /// Report `.timedOut(requestedAt:at:)` after the delay. Replaces a running timeout.
    case armTimeout(requestedAt: Date, after: TimeInterval)
    case cancelTimeout
    /// Store, or with `nil` clear, the launch that blocks new launches until its quarantine passes.
    case storeUnresolvedLaunch(Date?)
    /// Over `mirror` (or, with `nil`, the latest mirrored session) and WatchConnectivity `sendMessage`.
    case sendNow(WatchWorkoutMessage, over: WatchLaunchHandshake.MirrorID?)
    /// The launch's result, for the waiting `prepareWatchSession`.
    case finished(AppleHealthWatchLaunchResult)
}
