import Foundation
import SwiftData

/// The Current Owner's Unfinished Sync Work (GLOSSARY.md): the active outbox
/// entries sync will send for them. That is their own entries, plus the
/// ownerless entries they can claim by `SyncOutboxClaimEligibility`, the rule
/// `SyncCoordinator` claims by before it pushes. With no Current Owner there
/// is none, since sync waits for one.
///
/// Another owner's entries never count. Neither do ownerless entries the
/// owner can't claim: sync never sends them, so counting them showed changes
/// waiting, or a failure, that no sync could clear.
public struct UnfinishedSyncWork {
    /// In the order they were given or fetched.
    public let entries: [SyncOutboxEntry]

    init(entries: [SyncOutboxEntry]) {
        self.entries = entries
    }

    /// Picks the owner's work from entries the caller already holds, such as
    /// a view's query results.
    public init(
        ownerTokenIdentifier: String?,
        among candidates: [SyncOutboxEntry],
        context: ModelContext
    ) {
        guard let ownerTokenIdentifier else {
            self.init(entries: [])
            return
        }
        let active = candidates.filter { $0.isActive && $0.entityKind?.isV1Synced == true }
        let claimable = (try? SyncOutboxClaimEligibility.claimableEntries(
            active.filter { $0.ownerTokenIdentifier == nil },
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context
        )) ?? []
        let claimableIDs = Set(claimable.map(\.id))
        self.init(entries: active.filter { entry in
            entry.ownerTokenIdentifier == ownerTokenIdentifier || claimableIDs.contains(entry.id)
        })
    }

    /// Reads the owner's work from the store.
    init(ownerTokenIdentifier: String?, context: ModelContext) {
        guard let ownerTokenIdentifier else {
            self.init(entries: [])
            return
        }
        let completedStatus = SyncOutboxStatus.completed.rawValue
        let candidates = (try? context.fetch(FetchDescriptor<SyncOutboxEntry>(
            predicate: #Predicate { entry in
                entry.statusRaw != completedStatus
                    && (entry.ownerTokenIdentifier == ownerTokenIdentifier || entry.ownerTokenIdentifier == nil)
            }
        ))) ?? []
        self.init(ownerTokenIdentifier: ownerTokenIdentifier, among: candidates, context: context)
    }

    public var isEmpty: Bool {
        entries.isEmpty
    }

    /// Entries the next run sends: pending, or in flight when a run stopped.
    public var waiting: [SyncOutboxEntry] {
        entries.filter { $0.status == .pending || $0.status == .inFlight }
    }

    /// Entries whose last push failed. Sync retries them.
    public var failed: [SyncOutboxEntry] {
        entries.filter { $0.status == .failed }
    }

    /// Entries the cloud turned down too often. They wait for Retry.
    public var blocked: [SyncOutboxEntry] {
        entries.filter { $0.status == .blocked }
    }
}
