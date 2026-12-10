import Foundation

/// What this device knows about one workout's Apple Health copy (ADR 0005, "The ledger").
///
/// Roles are relative to the device that runs the recorder, so the same ledger works on an iPhone
/// and on a Watch that records its own workouts. Each state holds only the data valid in it.
public struct AppleHealthLedgerEntry: Codable, Equatable, Sendable {
    /// Who saves the workout to Health.
    enum Writer: Codable, Equatable, Sendable {
        case thisDevice
        /// The Baros app on the paired device. It saves only on a `finish` that names this claim token.
        case pairedDevice(token: UUID)
    }

    /// A live session started on this device, or launched on the paired device.
    struct Session: Codable, Equatable, Sendable {
        var startedAt: Date
        /// The sync version the session started with. Every later save is higher.
        var syncVersion: Int64

        func hasExpired(at now: Date) -> Bool {
            now.timeIntervalSince(startedAt) > AppleHealthEnvironment.maximumSessionAge
        }
    }

    /// The Health copy as this device last wrote or found it.
    struct HealthCopy: Codable, Equatable, Sendable {
        var writer: Writer
        var syncVersion: Int64?
        var startedAt: Date?
        var endedAt: Date?
        /// A save completed on this device, or a lookup found the copy, so a later missing copy means the
        /// person deleted it in Health. Otherwise the copy may not be readable here yet: saved while the
        /// phone was locked, or saved on the paired device and still syncing to this one.
        var isSaveConfirmed: Bool
        /// When a lookup first missed an unconfirmed copy. After `unconfirmedCopyWait` without it appearing,
        /// it's treated as deleted in Health, so edits and deletes stop looking for it.
        ///
        /// Added after build 212, which ignores it. Left out of the stored entry while `nil`.
        var missingSince: Date? = nil

        /// How long an unconfirmed copy may stay missing before it counts as deleted in Health. A Watch copy
        /// reaches the iPhone only when Health syncs, which can wait until the Watch is back in range.
        static let unconfirmedCopyWait: TimeInterval = 14 * 24 * 60 * 60
    }

    /// The command the paired device hasn't acknowledged yet. It is resent until it is.
    enum PendingCommand: Codable, Equatable, Sendable {
        /// The paired device saves the workout with these times and version.
        case finish(startedAt: Date, endedAt: Date, syncVersion: Int64)
        case discard

        func watchCommand(workoutID: UUID, token: UUID) -> AppleHealthWatchCommand {
            switch self {
            case let .finish(_, endedAt, _): .finish(workoutID: workoutID, token: token, endedAt: endedAt)
            case .discard: .discard(workoutID: workoutID, token: token)
            }
        }
    }

    enum State: Codable, Equatable, Sendable {
        /// Seen active on this device, and no writer is chosen. The session is a paired-device launch that
        /// was cut off before any claim; the fallback can still save the workout at finish.
        case observed(Session?)
        /// The paired device's app is being launched. No claim has been sent, so there's no writer yet.
        case launchingPairedDevice(Session)
        /// This device is the writer and its live session is recording.
        case recording(Session?)
        /// This device is the writer, but its live session ended early or never started. The fallback
        /// saves the workout at finish.
        case sessionLost(Session?)
        /// The paired device is the writer and records the workout. Once a claim is sent, the outcome is
        /// "paired device or nothing".
        case pairedDeviceRecording(token: UUID, Session)
        /// A command was sent to the paired device and waits for its acknowledgement.
        case awaitingPairedDevice(token: UUID, PendingCommand)
        /// A Health copy was saved. Later date or duration edits replace it; a tombstone deletes it.
        case saved(HealthCopy)
        /// The Baros workout was deleted and its Health copy was confirmed to exist; the delete may not
        /// have finished. A retry that finds nothing means Baros already deleted it.
        case deletingWithWorkout(HealthCopy)
        /// The Baros workout was deleted, so Baros deleted its Health copy. If the delete is reverted,
        /// the workout is saved again.
        case deletedWithWorkout(HealthCopy)
        /// Terminal: the person deleted the Health copy in the Health app. It is never restored.
        ///
        /// Builds before #554 stored the copy's writer here. It's ignored when read; those builds can't read
        /// the entry without it and drop it, which for a terminal entry changes nothing.
        case removedInHealth
        /// Terminal: this workout never gets a Health copy from this device. Nothing the paired device sends
        /// later revives it: its messages act only on a live claim.
        ///
        /// Builds before #554 stored an optional writer here. It's ignored when read.
        case abandoned
    }

    /// The state's case without its data, for checks and display that don't need the data.
    public enum Phase: Equatable, Sendable {
        case observed
        case launchingPairedDevice
        case recording
        case awaitingPairedDevice
        case sessionLost
        case saved
        case deletingWithWorkout
        case deletedWithWorkout
        case removedInHealth
        case abandoned
    }

    public let workoutID: UUID
    var state: State

    public var phase: Phase {
        switch state {
        case .observed: .observed
        case .launchingPairedDevice: .launchingPairedDevice
        case .recording, .pairedDeviceRecording: .recording
        case .awaitingPairedDevice: .awaitingPairedDevice
        case .sessionLost: .sessionLost
        case .saved: .saved
        case .deletingWithWorkout: .deletingWithWorkout
        case .deletedWithWorkout: .deletedWithWorkout
        case .removedInHealth: .removedInHealth
        case .abandoned: .abandoned
        }
    }

    /// `nil` until a writer is chosen, and once the entry is terminal.
    var writer: Writer? {
        switch state {
        case .observed, .launchingPairedDevice: nil
        case .recording, .sessionLost: .thisDevice
        case let .pairedDeviceRecording(token, _), let .awaitingPairedDevice(token, _): .pairedDevice(token: token)
        case let .saved(copy), let .deletingWithWorkout(copy), let .deletedWithWorkout(copy): copy.writer
        case .removedInHealth, .abandoned: nil
        }
    }

    /// The paired device's claim while it may still record or save. Its messages act only on this claim.
    var liveClaimToken: UUID? {
        switch state {
        case let .pairedDeviceRecording(token, _), let .awaitingPairedDevice(token, _): token
        default: nil
        }
    }

    var session: Session? {
        switch state {
        case let .observed(session), let .recording(session), let .sessionLost(session): session
        case let .launchingPairedDevice(session), let .pairedDeviceRecording(_, session): session
        default: nil
        }
    }

    var copy: HealthCopy? {
        switch state {
        case let .saved(copy), let .deletingWithWorkout(copy), let .deletedWithWorkout(copy): copy
        default: nil
        }
    }

    /// The sync version this device last saved or started a session with; the next save is higher.
    var lastWrittenVersion: Int64? {
        if let copy { copy.syncVersion } else { session?.syncVersion }
    }

    var isTerminal: Bool {
        phase == .removedInHealth || phase == .abandoned
    }
}

/// Device-local storage for the ledger. It is never a SwiftData model and never syncs (ADR 0005).
@MainActor
public final class AppleHealthLedgerStore {
    /// Versioned so a ledger written in an earlier shape is ignored rather than misread.
    public nonisolated static let standardKey = "Baros.AppleHealth.ledger.v2"

    private let defaults: UserDefaults
    private let key: String
    private var cache: [UUID: AppleHealthLedgerEntry]

    public init(defaults: UserDefaults = .standard, key: String = AppleHealthLedgerStore.standardKey) {
        self.defaults = defaults
        self.key = key
        cache = Self.load(from: defaults, key: key)
    }

    public var entries: [UUID: AppleHealthLedgerEntry] {
        cache
    }

    public func entry(for workoutID: UUID) -> AppleHealthLedgerEntry? {
        cache[workoutID]
    }

    public func save(_ entry: AppleHealthLedgerEntry) {
        guard cache[entry.workoutID] != entry else { return }
        cache[entry.workoutID] = entry
        persist()
    }

    public func remove(_ workoutIDs: some Sequence<UUID>) {
        var didRemove = false
        for workoutID in workoutIDs where cache.removeValue(forKey: workoutID) != nil {
            didRemove = true
        }
        if didRemove { persist() }
    }

    public func removeAll() {
        cache = [:]
        defaults.removeObject(forKey: key)
    }

    private func persist() {
        let stored = cache.values.sorted { $0.workoutID.uuidString < $1.workoutID.uuidString }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        defaults.set(data, forKey: key)
    }

    private static func load(from defaults: UserDefaults, key: String) -> [UUID: AppleHealthLedgerEntry] {
        guard
            let data = defaults.data(forKey: key),
            let stored = try? JSONDecoder().decode([StoredEntry].self, from: data)
        else { return [:] }
        let entries = stored.compactMap(\.entry)
        return Dictionary(entries.map { ($0.workoutID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Decodes one entry, or nothing if this build can't read it (for example, a state added by a later
    /// build), so one unreadable entry doesn't cost the others their link to a Health copy.
    private struct StoredEntry: Decodable {
        let entry: AppleHealthLedgerEntry?

        init(from decoder: any Decoder) {
            entry = try? AppleHealthLedgerEntry(from: decoder)
        }
    }
}
