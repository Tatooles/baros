import Foundation
import SwiftData

@MainActor
struct SyncOutboxRecorder {
    /// The device clock, for the outbox's own bookkeeping times.
    let clock: () -> Date

    init(clock: @escaping () -> Date = { .now }) {
        self.clock = clock
    }

    struct CreateRecord {
        let entityKind: SyncEntityKind
        let entityID: UUID
    }

    private struct EntryKey: Hashable {
        let entityKind: SyncEntityKind
        let entityID: UUID
        let ownerTokenIdentifier: String?
    }

    func recordCreate(
        entityKind: SyncEntityKind,
        entityID: UUID,
        ownerTokenIdentifier: String?,
        context: ModelContext,
        now: Date
    ) throws {
        guard entityKind.isV1Synced else { return }

        let entry = try activeEntry(
            entityKind: entityKind,
            entityID: entityID,
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context
        )
        coalesceCreate(
            entityKind: entityKind,
            entityID: entityID,
            ownerTokenIdentifier: ownerTokenIdentifier,
            existingEntry: entry,
            context: context,
            now: now
        )
    }

    /// `recordCreate` for a caller that already holds the record's waiting
    /// entries for this owner.
    func recordCreate(
        entityKind: SyncEntityKind,
        entityID: UUID,
        ownerTokenIdentifier: String?,
        activeEntries: [SyncOutboxEntry],
        context: ModelContext,
        now: Date
    ) {
        guard entityKind.isV1Synced else { return }

        coalesceCreate(
            entityKind: entityKind,
            entityID: entityID,
            ownerTokenIdentifier: ownerTokenIdentifier,
            existingEntry: activeEntries.min(by: Self.activeEntryPrecedes),
            context: context,
            now: now
        )
    }

    func recordCreates(
        _ records: [CreateRecord],
        ownerTokenIdentifier: String?,
        context: ModelContext,
        now: Date
    ) throws {
        let records = records.filter { $0.entityKind.isV1Synced }
        guard !records.isEmpty else { return }

        let entityIDs = Array(Set(records.map(\.entityID)))
        let entityKinds = Array(Set(records.map { $0.entityKind.rawValue }))
        let completedStatus = SyncOutboxStatus.completed.rawValue
        let entries = try context.fetch(FetchDescriptor<SyncOutboxEntry>(
            predicate: #Predicate { entry in
                entityIDs.contains(entry.entityID)
                    && entityKinds.contains(entry.entityKindRaw)
                    && entry.ownerTokenIdentifier == ownerTokenIdentifier
                    && entry.statusRaw != completedStatus
                    && entry.operationRaw != ""
            }
        ))
        var entriesByKey: [EntryKey: [SyncOutboxEntry]] = [:]
        for entry in entries where entry.operation != nil {
            guard let entityKind = entry.entityKind else { continue }
            let key = EntryKey(
                entityKind: entityKind,
                entityID: entry.entityID,
                ownerTokenIdentifier: entry.ownerTokenIdentifier
            )
            entriesByKey[key, default: []].append(entry)
        }

        for record in records {
            let key = EntryKey(
                entityKind: record.entityKind,
                entityID: record.entityID,
                ownerTokenIdentifier: ownerTokenIdentifier
            )
            let existingEntry = entriesByKey[key]?.min(by: Self.activeEntryPrecedes)
            let entry = coalesceCreate(
                entityKind: record.entityKind,
                entityID: record.entityID,
                ownerTokenIdentifier: ownerTokenIdentifier,
                existingEntry: existingEntry,
                context: context,
                now: now
            )
            if existingEntry == nil {
                entriesByKey[key, default: []].append(entry)
            }
        }
    }

    @discardableResult
    private func coalesceCreate(
        entityKind: SyncEntityKind,
        entityID: UUID,
        ownerTokenIdentifier: String?,
        existingEntry: SyncOutboxEntry?,
        context: ModelContext,
        now: Date
    ) -> SyncOutboxEntry {
        if let entry = existingEntry {
            if entry.operation != .delete && entry.fieldScope == nil {
                entry.operation = .create
            }
            entry.refreshPending(now: now)
            return entry
        }

        let entry = SyncOutboxEntry(
            entityKind: entityKind,
            entityID: entityID,
            operation: .create,
            ownerTokenIdentifier: ownerTokenIdentifier,
            now: now
        )
        context.insert(entry)
        return entry
    }

    private static func activeEntryPrecedes(_ lhs: SyncOutboxEntry, _ rhs: SyncOutboxEntry) -> Bool {
        if lhs.createdAt == rhs.createdAt {
            return lhs.updatedAt < rhs.updatedAt
        }
        return lhs.createdAt < rhs.createdAt
    }

    /// `previousUpdatedAt` is the record's stamp before a scoped edit. When the
    /// waiting edit changed the other group, that stamp is its time.
    func recordUpdate(
        entityKind: SyncEntityKind,
        entityID: UUID,
        ownerTokenIdentifier: String?,
        fieldScope: SyncFieldScope? = nil,
        previousUpdatedAt: Date? = nil,
        context: ModelContext,
        now: Date
    ) throws {
        guard entityKind.isV1Synced else { return }

        if let entry = try activeEntry(
            entityKind: entityKind,
            entityID: entityID,
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context
        ) {
            if entityKind == .loggedExercise, entry.operation == .create, let fieldScope {
                // The server may already have the row even if its reply was lost.
                entry.operation = .update
                entry.fieldScope = fieldScope
                entry.otherScopeUpdatedAt = nil
                entry.pendingCreateUpdatedAt = fieldScope == .layout ? previousUpdatedAt?.timeIntervalSince1970 : nil
            } else if entry.operation == .update, entry.fieldScope != fieldScope {
                if entry.fieldScope != nil, let fieldScope, let previousUpdatedAt {
                    entry.fieldScope = fieldScope
                    entry.otherScopeUpdatedAt = previousUpdatedAt.timeIntervalSince1970
                } else {
                    // Either edit covers the whole record.
                    entry.fieldScope = nil
                    entry.otherScopeUpdatedAt = nil
                }
                entry.pendingCreateUpdatedAt = nil
            }
            entry.refreshPending(now: now)
            return
        }

        let entry = SyncOutboxEntry(
            entityKind: entityKind,
            entityID: entityID,
            operation: .update,
            ownerTokenIdentifier: ownerTokenIdentifier,
            now: now
        )
        entry.fieldScope = fieldScope
        context.insert(entry)
    }

    func recordDelete(
        entityKind: SyncEntityKind,
        entityID: UUID,
        ownerTokenIdentifier: String?,
        context: ModelContext,
        now: Date
    ) throws {
        guard entityKind.isV1Synced else { return }

        if let entry = try activeEntry(
            entityKind: entityKind,
            entityID: entityID,
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context
        ) {
            if entry.operation == .create && !entry.hasBeenAttempted {
                context.delete(entry)
                return
            }

            entry.operation = .delete
            entry.createdAt = now
            entry.refreshPending(now: now)
            return
        }

        context.insert(
            SyncOutboxEntry(
                entityKind: entityKind,
                entityID: entityID,
                operation: .delete,
                ownerTokenIdentifier: ownerTokenIdentifier,
                now: now
            )
        )
    }

    /// For a record whose parent's delete is recorded too. The server deletes
    /// what is under a deleted workout or logged exercise, so the record needs
    /// its own delete only to replace an upload that is waiting or in flight.
    func recordDeleteIfWaiting(
        entityKind: SyncEntityKind,
        entityID: UUID,
        ownerTokenIdentifier: String?,
        context: ModelContext,
        now: Date
    ) throws {
        guard try activeEntry(
            entityKind: entityKind,
            entityID: entityID,
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context
        ) != nil else { return }

        try recordDelete(
            entityKind: entityKind,
            entityID: entityID,
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context,
            now: now
        )
    }

    func markInFlight(_ entry: SyncOutboxEntry, now: Date) {
        entry.attemptCount += 1
        entry.lastAttemptAt = now
        entry.lastErrorMessage = nil
        entry.updatedAt = now
        entry.status = .inFlight
    }

    func markFailed(_ entry: SyncOutboxEntry, message: String, now: Date) {
        entry.status = .failed
        entry.lastErrorMessage = message
        entry.updatedAt = now
    }

    func markPendingForRetry(_ entry: SyncOutboxEntry, now: Date) {
        entry.status = .pending
        entry.lastErrorMessage = nil
        entry.updatedAt = now
    }

    func restoreFailed(_ entry: SyncOutboxEntry, message: String?, now: Date) {
        entry.status = .failed
        entry.lastErrorMessage = message
        entry.updatedAt = now
    }

    /// Records a server rejection: backs the entry off, and dead-letters it
    /// once it has been rejected often enough over a long enough time.
    func markRejected(_ entry: SyncOutboxEntry, code: String?, message: String, now: Date) {
        // A clock moved backwards must not hold off the dead-letter forever,
        // nor make it come early.
        if let firstRejectedAt = entry.firstRejectedAt, firstRejectedAt > now {
            entry.firstRejectedAt = now
        }
        entry.rejectionCount += 1
        entry.firstRejectedAt = entry.firstRejectedAt ?? now
        entry.lastRejectionCode = code
        entry.lastErrorMessage = message
        entry.updatedAt = now
        entry.nextAttemptAt = now.addingTimeInterval(SyncRejectionPolicy.backoff(afterRejections: entry.rejectionCount))
        entry.status = SyncRejectionPolicy.shouldBlock(
            rejectionCount: entry.rejectionCount,
            firstRejectedAt: entry.firstRejectedAt,
            now: now
        ) ? .blocked : .failed
    }

    /// A failure on this device: retried after a short wait, never counted.
    func markLocalFailure(_ entry: SyncOutboxEntry, message: String, now: Date) {
        entry.status = .failed
        entry.lastErrorMessage = message
        entry.updatedAt = now
        entry.nextAttemptAt = now.addingTimeInterval(SyncRejectionPolicy.firstBackoff)
    }

    /// The person's Retry: sends blocked and backed-off entries again now,
    /// with a fresh rejection count. Returns how many entries it re-queued.
    @discardableResult
    func retryRejectedEntries(ownerTokenIdentifier: String, context: ModelContext) throws -> Int {
        let blockedStatus = SyncOutboxStatus.blocked.rawValue
        let failedStatus = SyncOutboxStatus.failed.rawValue
        let entries = try context.fetch(FetchDescriptor<SyncOutboxEntry>(
            predicate: #Predicate { entry in
                (entry.statusRaw == blockedStatus || entry.statusRaw == failedStatus)
                    && entry.ownerTokenIdentifier == ownerTokenIdentifier
            }
        ))
        let now = clock()
        for entry in entries {
            entry.resetRejections()
            if entry.status == .blocked {
                entry.status = .pending
                entry.updatedAt = now
            }
        }
        return entries.count
    }

    func removeCompleted(_ entry: SyncOutboxEntry, context: ModelContext) {
        guard entry.status == .inFlight else {
            return
        }

        context.delete(entry)
    }

    func enqueueOwnedV1SyncableRecords(
        ownerTokenIdentifier: String,
        context: ModelContext,
        now: Date
    ) throws {
        for settings in try context.fetch(FetchDescriptor<UserSettings>())
            where settings.syncOwnerTokenIdentifier == ownerTokenIdentifier {
            try recordBootstrapEntry(
                entityKind: .userSettings,
                entityID: settings.id,
                isDeleted: settings.isDeleted,
                ownerTokenIdentifier: ownerTokenIdentifier,
                context: context,
                now: now
            )
        }

        for exercise in try context.fetch(FetchDescriptor<Exercise>())
            where exercise.syncOwnerTokenIdentifier == ownerTokenIdentifier {
            try recordBootstrapEntry(
                entityKind: .exercise,
                entityID: exercise.id,
                isDeleted: exercise.isDeleted,
                ownerTokenIdentifier: ownerTokenIdentifier,
                context: context,
                now: now
            )
        }

        for template in try context.fetch(FetchDescriptor<WorkoutTemplate>())
            where template.syncOwnerTokenIdentifier == ownerTokenIdentifier {
            try recordBootstrapEntry(
                entityKind: .workoutTemplate,
                entityID: template.id,
                isDeleted: template.isDeleted,
                ownerTokenIdentifier: ownerTokenIdentifier,
                context: context,
                now: now
            )
        }

        for session in try context.fetch(FetchDescriptor<WorkoutSession>())
            where session.status != .active
                && session.syncOwnerTokenIdentifier == ownerTokenIdentifier {
            try recordBootstrapEntry(
                entityKind: .workoutSession,
                entityID: session.id,
                isDeleted: session.isDeleted,
                ownerTokenIdentifier: ownerTokenIdentifier,
                context: context,
                now: now
            )

            for loggedExercise in session.loggedExercises {
                try recordBootstrapEntry(
                    entityKind: .loggedExercise,
                    entityID: loggedExercise.id,
                    isDeleted: loggedExercise.isDeleted,
                    ownerTokenIdentifier: ownerTokenIdentifier,
                    context: context,
                    now: now
                )

                for set in loggedExercise.sets {
                    try recordBootstrapEntry(
                        entityKind: .loggedSet,
                        entityID: set.id,
                        isDeleted: set.isDeleted,
                        ownerTokenIdentifier: ownerTokenIdentifier,
                        context: context,
                        now: now
                    )
                }
            }
        }
    }

    func pendingEntries(context: ModelContext) throws -> [SyncOutboxEntry] {
        let pendingStatus = SyncOutboxStatus.pending.rawValue
        return try context.fetch(FetchDescriptor<SyncOutboxEntry>(
            predicate: #Predicate { entry in
                entry.statusRaw == pendingStatus
            }
        ))
            .filter { entry in
                guard let entityKind = entry.entityKind, entityKind.isV1Synced else {
                    return false
                }
                guard entry.operation != nil else {
                    return false
                }
                return true
            }
            .sorted { lhs, rhs in
                if lhs.updatedAt == rhs.updatedAt {
                    return lhs.createdAt < rhs.createdAt
                }

                return lhs.updatedAt < rhs.updatedAt
            }
    }

    func pendingEntries(
        ownerTokenIdentifier: String,
        context: ModelContext
    ) throws -> [SyncOutboxEntry] {
        let pendingStatus = SyncOutboxStatus.pending.rawValue
        let descriptor = FetchDescriptor<SyncOutboxEntry>(
            predicate: #Predicate { entry in
                entry.statusRaw == pendingStatus
                    && entry.ownerTokenIdentifier == ownerTokenIdentifier
                    && entry.operationRaw != ""
            },
            sortBy: [
                SortDescriptor(\.updatedAt),
                SortDescriptor(\.createdAt),
            ]
        )

        return try context.fetch(descriptor)
            .filter { entry in
                guard let entityKind = entry.entityKind, entityKind.isV1Synced else {
                    return false
                }
                return entry.operation != nil
            }
    }

    func entriesForPush(
        ownerTokenIdentifier: String,
        context: ModelContext
    ) throws -> [SyncOutboxEntry] {
        let pendingStatus = SyncOutboxStatus.pending.rawValue
        let failedStatus = SyncOutboxStatus.failed.rawValue
        let descriptor = FetchDescriptor<SyncOutboxEntry>(
            predicate: #Predicate { entry in
                (entry.statusRaw == pendingStatus || entry.statusRaw == failedStatus)
                    && entry.ownerTokenIdentifier == ownerTokenIdentifier
                    && entry.operationRaw != ""
            },
            sortBy: [
                SortDescriptor(\SyncOutboxEntry.updatedAt),
                SortDescriptor(\SyncOutboxEntry.createdAt),
            ]
        )

        return try context.fetch(descriptor)
            .filter { entry in
                guard let entityKind = entry.entityKind, entityKind.isV1Synced else {
                    return false
                }
                return entry.operation != nil
            }
    }

    private func activeEntry(
        entityKind: SyncEntityKind,
        entityID: UUID,
        ownerTokenIdentifier: String?,
        context: ModelContext
    ) throws -> SyncOutboxEntry? {
        let entityKindRaw = entityKind.rawValue
        let completedStatus = SyncOutboxStatus.completed.rawValue
        return try context.fetch(FetchDescriptor<SyncOutboxEntry>(
            predicate: #Predicate { entry in
                entry.entityKindRaw == entityKindRaw
                    && entry.entityID == entityID
                    && entry.ownerTokenIdentifier == ownerTokenIdentifier
                    && entry.statusRaw != completedStatus
                    && entry.operationRaw != ""
            }
        ))
            .filter { entry in
                entry.operation != nil
            }
            .sorted(by: Self.activeEntryPrecedes)
            .first
    }

    private func recordBootstrapEntry(
        entityKind: SyncEntityKind,
        entityID: UUID,
        isDeleted: Bool,
        ownerTokenIdentifier: String?,
        context: ModelContext,
        now: Date
    ) throws {
        guard try activeEntry(
            entityKind: entityKind,
            entityID: entityID,
            ownerTokenIdentifier: ownerTokenIdentifier,
            context: context
        ) == nil else {
            return
        }

        if isDeleted {
            try recordDelete(
                entityKind: entityKind,
                entityID: entityID,
                ownerTokenIdentifier: ownerTokenIdentifier,
                context: context,
                now: now
            )
        } else {
            try recordCreate(
                entityKind: entityKind,
                entityID: entityID,
                ownerTokenIdentifier: ownerTokenIdentifier,
                context: context,
                now: now
            )
        }
    }
}
