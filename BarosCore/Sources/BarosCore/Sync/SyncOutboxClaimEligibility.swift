import Foundation
import SwiftData

/// Which ownerless outbox entries an owner may claim. `SyncCoordinator`
/// claims by it before a push, and `UnfinishedSyncWork` counts by it, so the
/// work Baros shows is the work sync sends.
///
/// An entry is claimable when its record is stored here and is unowned or
/// already the owner's. A workout, logged exercise, or set goes by its
/// workout, which must be the owner's, or unowned while the entry is active.
enum SyncOutboxClaimEligibility {
    static func canClaim(
        entry: SyncOutboxEntry,
        ownerTokenIdentifier: String,
        context: ModelContext
    ) throws -> Bool {
        try !claimableEntries(
            [entry],
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context
        ).isEmpty
    }

    /// The entries the owner may claim, in their given order. Reads each
    /// entity kind's records in batches rather than one fetch per entry.
    static func claimableEntries(
        _ entries: [SyncOutboxEntry],
        ownerTokenIdentifier: String,
        context: ModelContext
    ) throws -> [SyncOutboxEntry] {
        var idsByKind: [SyncEntityKind: Set<UUID>] = [:]
        for entry in entries {
            guard let entityKind = entry.entityKind else { continue }
            idsByKind[entityKind, default: []].insert(entry.entityID)
        }

        var owners: [SyncOutboxKey: RecordOwner] = [:]
        for (entityKind, ids) in idsByKind {
            for (id, owner) in try recordOwners(entityKind: entityKind, ids: Array(ids), context: context) {
                owners[SyncOutboxKey(kind: entityKind, id: id)] = owner
            }
        }

        return entries.filter { entry in
            guard let key = entry.outboxKey else { return false }
            switch owners[key] {
            case nil:
                return false
            case let .record(recordOwner):
                return recordOwner == nil || recordOwner == ownerTokenIdentifier
            case let .workout(workoutOwner):
                return workoutOwner == ownerTokenIdentifier || (workoutOwner == nil && entry.isActive)
            }
        }
    }

    /// Who owns the record an entry is for.
    private enum RecordOwner {
        /// Settings, an exercise, or a template, owned directly.
        case record(String?)
        /// A workout, or a logged exercise or set, owned through its workout.
        case workout(String?)
    }

    /// Records not stored here, and logged exercises or sets without a
    /// workout, are left out.
    private static func recordOwners(
        entityKind: SyncEntityKind,
        ids: [UUID],
        context: ModelContext
    ) throws -> [UUID: RecordOwner] {
        var owners: [UUID: RecordOwner] = [:]
        for batch in batches(of: ids) {
            let pairs: [(UUID, RecordOwner)]
            switch entityKind {
            case .userSettings:
                pairs = try context.fetch(FetchDescriptor<UserSettings>(
                    predicate: #Predicate { batch.contains($0.id) }
                )).map { ($0.id, .record($0.syncOwnerTokenIdentifier)) }
            case .exercise:
                pairs = try context.fetch(FetchDescriptor<Exercise>(
                    predicate: #Predicate { batch.contains($0.id) }
                )).map { ($0.id, .record($0.syncOwnerTokenIdentifier)) }
            case .workoutTemplate:
                pairs = try context.fetch(FetchDescriptor<WorkoutTemplate>(
                    predicate: #Predicate { batch.contains($0.id) }
                )).map { ($0.id, .record($0.syncOwnerTokenIdentifier)) }
            case .workoutSession:
                pairs = try context.fetch(FetchDescriptor<WorkoutSession>(
                    predicate: #Predicate { batch.contains($0.id) }
                )).map { ($0.id, .workout($0.syncOwnerTokenIdentifier)) }
            case .loggedExercise:
                pairs = try context.fetch(FetchDescriptor<LoggedExercise>(
                    predicate: #Predicate { batch.contains($0.id) }
                )).compactMap { loggedExercise in
                    loggedExercise.session.map { (loggedExercise.id, .workout($0.syncOwnerTokenIdentifier)) }
                }
            case .loggedSet:
                pairs = try context.fetch(FetchDescriptor<LoggedSet>(
                    predicate: #Predicate { batch.contains($0.id) }
                )).compactMap { set in
                    set.loggedExercise?.session.map { (set.id, .workout($0.syncOwnerTokenIdentifier)) }
                }
            case .healthDataLink, .seedMetadata:
                pairs = []
            }
            owners.merge(pairs) { first, _ in first }
        }
        return owners
    }

    /// Keeps each fetch's `IN` list well under SQLite's bound-variable limit.
    private static func batches(of ids: [UUID]) -> [[UUID]] {
        let size = 500
        return stride(from: 0, to: ids.count, by: size).map {
            Array(ids[$0..<min($0 + size, ids.count)])
        }
    }
}
