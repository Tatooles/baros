import Foundation
import Observation
import SwiftData

public struct WorkoutRest: Codable, Equatable {
    public let id: UUID
    public let sessionID: UUID
    let setID: UUID
    var participatingSetIDs: [UUID]? = nil

    var setIDs: [UUID] { participatingSetIDs ?? [setID] }
    public let startedAt: Date
    public var endsAt: Date
    public var wasSkipped: Bool

    public func remainingSeconds(at date: Date) -> Int {
        max(0, Int(endsAt.timeIntervalSince(date).rounded(.up)))
    }

    public func remainingFraction(at date: Date) -> Double {
        min(1, max(0, endsAt.timeIntervalSince(date) / max(1, endsAt.timeIntervalSince(startedAt))))
    }

    public func starterIsCompleted(in session: WorkoutSession) -> Bool {
        let completedIDs = Set(session.sortedLoggedExercises.flatMap { $0.sortedSets }
            .filter(\.isCompleted).map(\.id))
        return session.id == sessionID && setIDs.allSatisfy(completedIDs.contains)
    }
}

@Observable
public final class RestTimerPeriod {
    public var rest: WorkoutRest
    public var isFinished = false
    public var controlsExpanded = false

    init(rest: WorkoutRest) { self.rest = rest }
}

@Observable
public final class RestTimerSlot {
    public var period: RestTimerPeriod?
}

/// Scene state that matters to rest alerts. Control Center, Notification
/// Center, and the first permission prompt make the scene inactive, but the
/// app still owns the alert there; only background delivery is the OS's.
public enum RestTimerScenePhase {
    case foreground
    case background
}

@MainActor
public protocol RestNotificationScheduling {
    func schedule(_ rest: WorkoutRest, requestAuthorization: Bool)
    func remove()
}

@MainActor
public struct SilentRestNotifications: RestNotificationScheduling {
    public init() {}

    public func schedule(_ rest: WorkoutRest, requestAuthorization: Bool) {}
    public func remove() {}
}

@Observable
@MainActor
public final class RestTimerCoordinator {
    private var presented: RestTimerPeriod?
    public private(set) var isEnabled: Bool
    public private(set) var skipsRestAfterLastSet: Bool
    private(set) var inlineIsVisible: Bool?
    @ObservationIgnored private var slots: [UUID: WeakSlot] = [:]
    @ObservationIgnored private var presentedSlot: RestTimerSlot?
    @ObservationIgnored private var undoDeadline: Date?
    @ObservationIgnored private var savedRest: WorkoutRest?
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let persist: (WorkoutRest?) -> Void
    @ObservationIgnored private let persistEnabled: (Bool) -> Void
    @ObservationIgnored private let persistSkipsRestAfterLastSet: (Bool) -> Void
    @ObservationIgnored private let notifications: any RestNotificationScheduling
    @ObservationIgnored private let foregroundAlert: () -> Void
    @ObservationIgnored private let voiceOverRunning: () -> Bool
    @ObservationIgnored private let schedulesTasks: Bool
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var collapseTask: Task<Void, Never>?
    @ObservationIgnored private var scenePhase = RestTimerScenePhase.foreground
    @ObservationIgnored private var expiredInBackground = false

    public init(
        restoredRest: WorkoutRest? = nil,
        isEnabled: Bool = true,
        skipsRestAfterLastSet: Bool = false,
        clock: @escaping () -> Date = { .now },
        persist: @escaping (WorkoutRest?) -> Void = { _ in },
        persistEnabled: @escaping (Bool) -> Void = { _ in },
        persistSkipsRestAfterLastSet: @escaping (Bool) -> Void = { _ in },
        notifications: any RestNotificationScheduling = SilentRestNotifications(),
        foregroundAlert: @escaping () -> Void = {},
        voiceOverRunning: @escaping () -> Bool = { false },
        schedulesTasks: Bool = true
    ) {
        savedRest = restoredRest
        self.isEnabled = isEnabled
        self.skipsRestAfterLastSet = skipsRestAfterLastSet
        self.clock = clock
        self.persist = persist
        self.persistEnabled = persistEnabled
        self.persistSkipsRestAfterLastSet = persistSkipsRestAfterLastSet
        self.notifications = notifications
        self.foregroundAlert = foregroundAlert
        self.voiceOverRunning = voiceOverRunning
        self.schedulesTasks = schedulesTasks
    }

    /// The Watch, Live Activity and minimized workout stop counting as soon as Skip is tapped.
    public var current: RestTimerPeriod? {
        guard let presented, !presented.rest.wasSkipped else { return nil }
        return presented
    }

    public var headerPeriod: RestTimerPeriod? { inlineIsVisible == false ? presented : nil }

    public func slot(for setID: UUID) -> RestTimerSlot {
        if let slot = slots[setID]?.slot { return slot }
        let slot = RestTimerSlot()
        slots[setID] = WeakSlot(slot: slot)
        return slot
    }

    var liveSlotCount: Int { slots.values.count(where: { $0.slot != nil }) }

    public func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        persistEnabled(enabled)
        if !enabled { cancel() }
    }

    /// Applies from the next completed set. A rest that's already running keeps going.
    public func setSkipsRestAfterLastSet(_ skips: Bool) {
        guard skips != skipsRestAfterLastSet else { return }
        skipsRestAfterLastSet = skips
        persistSkipsRestAfterLastSet(skips)
    }

    func start(sessionID: UUID, setID: UUID, duration: Int, participatingSetIDs: [UUID]? = nil) {
        guard isEnabled else { return }
        clearPresentation()
        let now = clock()
        let rest = WorkoutRest(
            id: UUID(), sessionID: sessionID, setID: setID,
            participatingSetIDs: participatingSetIDs, startedAt: now, endsAt: now.addingTimeInterval(Double(max(1, duration))), wasSkipped: false)
        install(rest)
        notifications.schedule(rest, requestAuthorization: true)
        scheduleExpiry()
    }

    public func adjust(by seconds: TimeInterval) {
        guard let period = current, !period.isFinished else { return }
        period.rest.endsAt = max(clock().addingTimeInterval(1), period.rest.endsAt.addingTimeInterval(seconds))
        savedRest = period.rest
        persist(savedRest)
        notifications.schedule(period.rest, requestAuthorization: false)
        scheduleOpenedControlsCollapse()
        scheduleExpiry()
    }

    public func skip() {
        let now = clock()
        guard let period = current, !period.isFinished, period.rest.endsAt > now else { return }
        collapseControls()
        period.rest.wasSkipped = true
        savedRest = period.rest
        persist(savedRest)
        notifications.remove()
        let undoWindow: TimeInterval = voiceOverRunning() ? 10 : 4
        undoDeadline = min(now.addingTimeInterval(undoWindow), period.rest.endsAt)
        scheduleExpiry()
    }

    public func undoSkip(restID: UUID) {
        guard let period = presented, period.rest.id == restID, let undoDeadline else { return }
        guard clock() < undoDeadline else {
            clearPresentation()
            return
        }
        self.undoDeadline = nil
        period.rest.wasSkipped = false
        savedRest = period.rest
        persist(savedRest)
        notifications.schedule(period.rest, requestAuthorization: false)
        scheduleExpiry()
    }

    func cancel(ifStartedBy setID: UUID) {
        guard restForReconciliation?.setIDs.contains(setID) == true else { return }
        cancel()
    }

    func cancel(sessionID: UUID) {
        guard restForReconciliation?.sessionID == sessionID else { return }
        cancel()
    }

    func cancel() {
        clearPresentation()
        savedRest = nil
        persist(nil)
        notifications.remove()
    }

    public var restForReconciliation: WorkoutRest? { presented?.rest ?? savedRest }

    public func reconcile(with session: WorkoutSession?, ownerState: CurrentOwnerCoordinator.State = .localOnly) {
        guard isEnabled else {
            if restForReconciliation != nil { cancel() }
            return
        }
        if presented == nil, case .resolving(ownerTokenIdentifier: nil) = ownerState { return }
        guard let rest = restForReconciliation else { return }
        guard let session, session.status == .active, !session.isDeleted, rest.starterIsCompleted(in: session)
        else {
            cancel()
            return
        }
        guard presented == nil else { return }
        guard !rest.wasSkipped, rest.endsAt > clock() else {
            cancel()
            return
        }
        install(rest)
        // Its exercise can reopen collapsed, with no row to report that the timer is out of view.
        inlineIsVisible = false
        notifications.schedule(rest, requestAuthorization: false)
        scheduleExpiry()
    }

    public func setScenePhase(_ phase: RestTimerScenePhase) {
        if phase == .foreground, scenePhase == .background {
            expireIfNeeded()
            if expiredInBackground { notifications.remove() }
            expiredInBackground = false
        }
        scenePhase = phase
    }

    func expireIfNeeded() {
        if let undoDeadline {
            if clock() >= undoDeadline {
                clearPresentation()
            } else {
                scheduleExpiry()
            }
            return
        }
        guard let period = current, !period.isFinished, period.rest.endsAt <= clock() else { return }
        period.isFinished = true
        collapseControls()
        savedRest = nil
        persist(nil)
        if scenePhase == .foreground {
            notifications.remove()
            foregroundAlert()
        } else {
            expiredInBackground = true
        }
        if clock().timeIntervalSince(period.rest.endsAt) >= 4 {
            clearPresentation()
        }
    }

    public func reportInlineVisibility(_ visible: Bool, restID: UUID) {
        guard presented?.rest.id == restID, inlineIsVisible != visible else { return }
        inlineIsVisible = visible
        if visible { collapseControls() }
    }

    public func toggleControls() {
        guard let period = headerPeriod, !period.isFinished, !period.rest.wasSkipped else { return }
        period.controlsExpanded.toggle()
        scheduleOpenedControlsCollapse()
    }

    public func collapseControls() {
        collapseTask?.cancel()
        current?.controlsExpanded = false
    }

    private func install(_ rest: WorkoutRest) {
        let period = RestTimerPeriod(rest: rest)
        presented = period
        inlineIsVisible = nil
        slots = slots.filter { $0.value.slot != nil }
        // The set that completed the round owns the row. All partners still participate in cancellation.
        presentedSlot = slot(for: rest.setID)
        presentedSlot?.period = period
        savedRest = rest
        persist(rest)
    }

    private func clearPresentation() {
        expiryTask?.cancel()
        collapseTask?.cancel()
        presentedSlot?.period = nil
        presentedSlot = nil
        undoDeadline = nil
        presented = nil
        inlineIsVisible = nil
    }

    private func scheduleExpiry() {
        expiryTask?.cancel()
        guard schedulesTasks, let period = presented else { return }
        let delay = max(0, (undoDeadline ?? period.rest.endsAt).timeIntervalSince(clock()))
        expiryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled, self.presented === period else { return }
            self.expireIfNeeded()
            guard period.isFinished, self.presented === period else { return }
            let remaining = max(0, period.rest.endsAt.addingTimeInterval(4).timeIntervalSince(self.clock()))
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            guard self.presented === period else { return }
            self.clearPresentation()
        }
    }

    var isCollapseScheduled: Bool { collapseTask.map { !$0.isCancelled } ?? false }

    private func scheduleOpenedControlsCollapse() {
        collapseTask?.cancel()
        guard schedulesTasks, headerPeriod?.controlsExpanded == true, !voiceOverRunning() else { return }
        collapseTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.collapseControls()
        }
    }
}

private struct WeakSlot {
    weak var slot: RestTimerSlot?
}

enum RestDurationLookup {
    static func seconds(settings: UserSettings?) -> Int {
        settings?.defaultRestTimerSeconds ?? 90
    }
}
