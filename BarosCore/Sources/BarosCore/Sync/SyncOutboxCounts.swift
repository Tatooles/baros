import Foundation
import SwiftData

/// How much of an account's upload queue is waiting, failed or blocked, for
/// `SyncStatusDisplayState`. The store does the counting, because loading the
/// entries freezes the app once thousands are waiting.
public struct SyncOutboxCounts: Equatable {
    public private(set) var waiting = 0
    public private(set) var failed = 0
    /// One kind for each blocked entry.
    public private(set) var blockedEntityKinds: [SyncEntityKind] = []

    /// Counts the entries the current owner can see: theirs, and those with no
    /// owner yet. Includes unsaved changes, so it follows a running sync
    /// between saves. Signed out there is nothing to count.
    @MainActor
    public static func fetch(ownerTokenIdentifier: String?, context: ModelContext) -> SyncOutboxCounts {
        var counts = SyncOutboxCounts()
        guard let ownerTokenIdentifier else { return counts }
        let v1Kinds = SyncEntityKind.v1Synced

        func count(_ statuses: [SyncOutboxStatus], _ kinds: [SyncEntityKind]) -> Int {
            let statusesRaw = statuses.map(\.rawValue)
            let kindsRaw = kinds.map(\.rawValue)
            return (try? context.fetchCount(FetchDescriptor<SyncOutboxEntry>(
                predicate: #Predicate { entry in
                    statusesRaw.contains(entry.statusRaw)
                        && kindsRaw.contains(entry.entityKindRaw)
                        && (entry.ownerTokenIdentifier == ownerTokenIdentifier
                            || entry.ownerTokenIdentifier == nil)
                }
            ))) ?? 0
        }

        counts.waiting = count([.pending, .inFlight], v1Kinds)
        // Usually none, so one count covers both.
        guard count([.failed, .blocked], v1Kinds) > 0 else { return counts }
        counts.failed = count([.failed], v1Kinds)
        counts.blockedEntityKinds = v1Kinds.flatMap { kind in
            Array(repeating: kind, count: count([.blocked], [kind]))
        }
        return counts
    }
}

/// Tells a view when to fetch `SyncOutboxCounts` again.
@MainActor
public enum SyncOutboxRecount {
    /// The shortest time between two recounts, so a burst of uploads or saves
    /// doesn't recount for each one.
    public static let interval: Duration = .milliseconds(500)

    /// Calls `recount` now and after each later change, until cancelled.
    ///
    /// A running sync saves only every 25 uploads, and SwiftData announces
    /// nothing in between, so this recounts every `interval` instead. At other
    /// times it recounts on each save, and once more after a burst.
    public static func run(
        container: ModelContainer,
        isSyncing: Bool,
        pause: () async throws -> Void = { try await Task.sleep(for: interval) },
        recount: () -> Void
    ) async {
        // Keeps one save that arrives during a pause: enough to recount after it.
        let (saves, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let observer = NotificationCenter.default.addObserver(
            forName: ModelContext.didSave, object: nil, queue: nil
        ) { notification in
            if let context = notification.object as? ModelContext, context.container !== container { return }
            continuation.yield()
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        recount()
        do {
            if isSyncing {
                while true {
                    try await pause()
                    recount()
                }
            }
            for await _ in saves {
                recount()
                try await pause()
            }
        } catch {}
    }
}
