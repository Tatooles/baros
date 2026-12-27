import Foundation

/// A port of the server's conflict rule, `convex/sync/merge.ts`, for the
/// simulated server. `SimMergeVectorTests` checks every entry point the
/// server uses against vectors generated from the TypeScript.
enum SimMergeRule {
    static let versionStepSeconds = 0.001
    static let sameTimeToleranceSeconds = 1e-6

    struct StoredVersion: Equatable {
        /// Zero marks a placeholder tombstone.
        var createdAt: Double?
        var updatedAt: Double
        var deletedAt: Double?
        /// Milliseconds.
        var serverUpdatedAt: Double
        var syncOrder: Double?
        var layoutSyncOrder: Double?
        var publishedVersions: [Double]?
    }

    enum Scope: String {
        case layout, content

        var other: Scope { self == .layout ? .content : .layout }
    }

    typealias Fields = [String: NSObject]

    enum Base: Equatable {
        /// An installed build, which sends no base.
        case absent
        /// A current build's record never synced.
        case null
        case value(Double)
    }

    struct IncomingVersion: Equatable {
        var updatedAt: Double
        var deletedAt: Double?
        var base: Base
        var fieldScope: Scope?
        var otherScopeUpdatedAt: Double?
        var pendingCreateUpdatedAt: Double?
    }

    struct Merge: Equatable {
        var fields: Fields
        var decision: UpsertDecision
        /// Set with a patch that orders the layout.
        var layoutSyncOrder: Double?
    }

    enum UpsertDecision: Equatable {
        case insert(updatedAt: Double, deletedAt: Double?, syncOrder: Double, accepted: Bool)
        case patch(takeIncomingFields: Bool, updatedAt: Double, deletedAt: Double?, syncOrder: Double?, accepted: Bool)
        case ignore
    }

    enum TombstoneDecision: Equatable {
        case insertPlaceholder(updatedAt: Double, deletedAt: Double)
        case alreadyDeleted
        case tombstone(updatedAt: Double, deletedAt: Double)
    }

    static func effectiveStoredTime(_ stored: StoredVersion, nowSeconds: Double = .infinity) -> Double {
        min(stored.updatedAt, stored.serverUpdatedAt / 1000, nowSeconds)
    }

    static func isPlaceholder(_ stored: StoredVersion) -> Bool {
        stored.createdAt == 0
    }

    static func storedSyncOrder(_ stored: StoredVersion, nowSeconds: Double) -> Double {
        stored.syncOrder ?? effectiveStoredTime(stored, nowSeconds: nowSeconds)
    }

    static func nextSyncOrder(_ stored: StoredVersion?, _ incoming: IncomingVersion, nowSeconds: Double) -> Double {
        let own = incoming.base != .absent
            ? incoming.updatedAt
            : effectiveIncomingTime(incoming, nowSeconds: nowSeconds)
        guard let stored else { return own }
        return max(own, storedSyncOrder(stored, nowSeconds: nowSeconds) + versionStepSeconds)
    }

    static func effectiveIncomingTime(_ incoming: IncomingVersion, nowSeconds: Double) -> Double {
        min(incoming.updatedAt, nowSeconds)
    }

    static func clampToServerTime(_ timestamp: Double, nowSeconds: Double) -> Double {
        min(timestamp, nowSeconds)
    }

    static func sameTime(_ lhs: Double, _ rhs: Double) -> Bool {
        abs(lhs - rhs) <= sameTimeToleranceSeconds
    }

    static func incomingFieldsWin(_ stored: StoredVersion, _ incoming: IncomingVersion, nowSeconds: Double) -> Bool {
        switch incoming.base {
        case let .value(base):
            if base >= stored.updatedAt - sameTimeToleranceSeconds {
                return true
            }
            if incoming.updatedAt <= base + sameTimeToleranceSeconds {
                return false
            }
            return incoming.updatedAt > storedSyncOrder(stored, nowSeconds: nowSeconds)
        case .null:
            return incoming.updatedAt > storedSyncOrder(stored, nowSeconds: nowSeconds)
        case .absent:
            if incoming.updatedAt > nowSeconds && incoming.updatedAt <= stored.updatedAt {
                return false
            }
            let incomingTime = effectiveIncomingTime(incoming, nowSeconds: nowSeconds)
            let storedTime = effectiveStoredTime(stored, nowSeconds: nowSeconds)
            if incomingTime != storedTime {
                return incomingTime > storedTime
            }
            return incoming.updatedAt > stored.updatedAt
        }
    }

    static func decideUpsert(
        _ stored: StoredVersion?,
        _ incoming: IncomingVersion,
        nowSeconds: Double,
        sameContent: Bool,
        parentDeletedAt: Double?
    ) -> UpsertDecision {
        let uploaderHoldsLive = incoming.deletedAt == nil
        let requestedDeletedAt = incoming.deletedAt ?? parentDeletedAt
        func deletionVersion(_ base: Double) -> Double {
            uploaderHoldsLive ? base + versionStepSeconds : base
        }
        let syncOrder = nextSyncOrder(stored, incoming, nowSeconds: nowSeconds)

        guard let stored else {
            guard let requestedDeletedAt else {
                return .insert(updatedAt: incoming.updatedAt, deletedAt: nil, syncOrder: syncOrder, accepted: true)
            }
            return .insert(
                updatedAt: deletionVersion(incoming.updatedAt),
                deletedAt: clampToServerTime(requestedDeletedAt, nowSeconds: nowSeconds),
                syncOrder: syncOrder,
                accepted: !uploaderHoldsLive
            )
        }

        if stored.deletedAt == nil, requestedDeletedAt == nil, sameContent, sameTime(incoming.updatedAt, stored.updatedAt) {
            return .ignore
        }
        let fieldsWin = incomingFieldsWin(stored, incoming, nowSeconds: nowSeconds)

        if let storedDeletedAt = stored.deletedAt {
            if fieldsWin || isPlaceholder(stored) {
                return .patch(
                    takeIncomingFields: true,
                    updatedAt: max(deletionVersion(incoming.updatedAt), stored.updatedAt + versionStepSeconds),
                    deletedAt: storedDeletedAt,
                    syncOrder: syncOrder,
                    accepted: !uploaderHoldsLive
                )
            }
            if uploaderHoldsLive && incoming.updatedAt >= stored.updatedAt {
                return .patch(
                    takeIncomingFields: false,
                    updatedAt: incoming.updatedAt + versionStepSeconds,
                    deletedAt: storedDeletedAt,
                    syncOrder: nil,
                    accepted: false
                )
            }
            return .ignore
        }

        if let requestedDeletedAt {
            let inherited = uploaderHoldsLive
            return .patch(
                takeIncomingFields: fieldsWin,
                updatedAt: max(stored.updatedAt + versionStepSeconds, deletionVersion(incoming.updatedAt)),
                deletedAt: clampToServerTime(requestedDeletedAt, nowSeconds: nowSeconds),
                syncOrder: fieldsWin ? syncOrder : nil,
                accepted: !inherited && fieldsWin
            )
        }

        if fieldsWin {
            return .patch(
                takeIncomingFields: true,
                updatedAt: max(incoming.updatedAt, stored.updatedAt + versionStepSeconds),
                deletedAt: nil,
                syncOrder: syncOrder,
                accepted: true
            )
        }
        if incoming.updatedAt < stored.updatedAt {
            return .ignore
        }
        return .patch(
            takeIncomingFields: false,
            updatedAt: sameContent ? incoming.updatedAt : incoming.updatedAt + versionStepSeconds,
            deletedAt: nil,
            syncOrder: nil,
            accepted: false
        )
    }

    // MARK: Logged exercise groups

    static func sameSyncedFields(_ stored: Fields, _ fields: Fields) -> Bool {
        fields.allSatisfy { key, value in key == "updatedAt" || (stored[key] ?? NSNull()) == value }
    }

    static func loggedExerciseFields(_ fields: Fields, _ scope: Scope) -> Fields {
        let layout: Set = ["orderIndex", "supersetGroupID"]
        let metadata: Set = ["clientId", "createdAt", "updatedAt", "deletedAt"]
        return fields.filter { key, _ in
            scope == .layout ? layout.contains(key) : !layout.contains(key) && !metadata.contains(key)
        }
    }

    static let maxPublishedVersions = 64

    static func publishedVersions(_ stored: StoredVersion, updatedAt: Double, syncOrder: Double?) -> [Double]? {
        let content = syncOrder ?? stored.syncOrder ?? effectiveStoredTime(stored)
        if updatedAt <= content { return nil }
        var versions: [Double] = []
        for version in (stored.publishedVersions ?? []) + [stored.updatedAt, updatedAt] where !versions.contains(version) {
            versions.append(version)
        }
        return versions.filter { $0 > content }.suffix(maxPublishedVersions)
    }

    static func pendingNoteTime(_ stored: StoredVersion, _ incoming: IncomingVersion, content: Double) -> Double? {
        guard let time = incoming.pendingCreateUpdatedAt,
              time > content + sameTimeToleranceSeconds, time < incoming.updatedAt else { return nil }
        let versions = stored.publishedVersions ?? []
        if versions.count == maxPublishedVersions, time <= versions[0] { return nil }
        if sameTime(stored.updatedAt, time) || versions.contains(where: { sameTime($0, time) }) { return nil }
        return time
    }

    static func winningOtherEdit(
        _ stored: StoredVersion,
        _ incoming: IncomingVersion,
        other: Scope,
        fields: Fields,
        clocks: [Scope: Double],
        nowSeconds: Double
    ) -> (fields: Fields, order: Double)? {
        let group = loggedExerciseFields(fields, other)
        if let time = incoming.otherScopeUpdatedAt {
            var edit = incoming
            edit.updatedAt = time
            var version = stored
            version.syncOrder = clocks[other]
            guard incomingFieldsWin(version, edit, nowSeconds: nowSeconds) else { return nil }
            return (group, nextSyncOrder(version, edit, nowSeconds: nowSeconds))
        }
        guard other == .content, let time = pendingNoteTime(stored, incoming, content: clocks[.content]!) else { return nil }
        return (group.filter { $0.key == "notes" }, time)
    }

    static func mergeUpload(
        _ stored: (version: StoredVersion, fields: Fields)?,
        _ incoming: IncomingVersion,
        fields: Fields,
        nowSeconds: Double,
        parentDeletedAt: Double?
    ) -> Merge {
        func decide(_ version: StoredVersion?, sameContent: Bool) -> UpsertDecision {
            decideUpsert(version, incoming, nowSeconds: nowSeconds, sameContent: sameContent, parentDeletedAt: parentDeletedAt)
        }
        guard let (version, storedFields) = stored else {
            return Merge(fields: fields, decision: decide(nil, sameContent: false))
        }
        let scope = !isPlaceholder(version) && incoming.base != .absent ? incoming.fieldScope : nil
        if scope == nil && version.layoutSyncOrder == nil {
            return Merge(fields: fields, decision: decide(version, sameContent: sameSyncedFields(storedFields, fields)))
        }

        let content = storedSyncOrder(version, nowSeconds: nowSeconds)
        var clocks: [Scope: Double] = [.content: content, .layout: version.layoutSyncOrder ?? content]
        var ordered = version
        guard let scope else {
            ordered.syncOrder = max(clocks[.content]!, clocks[.layout]!)
            let decision = decide(ordered, sameContent: sameSyncedFields(storedFields, fields))
            guard case let .patch(_, _, _, syncOrder, _) = decision else { return Merge(fields: fields, decision: decision) }
            return Merge(fields: fields, decision: decision, layoutSyncOrder: syncOrder)
        }

        let group = loggedExerciseFields(fields, scope)
        let advancesScope = incoming.updatedAt > clocks[scope]!
        ordered.syncOrder = clocks[scope]
        let decision = decide(ordered, sameContent: !advancesScope && sameSyncedFields(storedFields, group))
        var deletedAt = version.deletedAt
        var won: (updatedAt: Double, order: Double, accepted: Bool)?
        if case let .patch(_, updatedAt, patchDeletedAt, syncOrder, accepted) = decision {
            deletedAt = patchDeletedAt
            won = syncOrder.map { (updatedAt, $0, accepted) }
        }
        let otherEdit = winningOtherEdit(version, incoming, other: scope.other, fields: fields, clocks: clocks, nowSeconds: nowSeconds)
        if won == nil && otherEdit == nil { return Merge(fields: group, decision: decision) }

        var written: Fields = [:]
        if let won {
            written = group
            clocks[scope] = won.order
        }
        if let otherEdit {
            written.merge(otherEdit.fields) { $1 }
            clocks[scope.other] = otherEdit.order
        }
        let merged = storedFields.merging(written) { $1 }
        let matches = won != nil && sameSyncedFields(merged, group.merging(loggedExerciseFields(fields, scope.other)) { $1 })
        return Merge(
            fields: written,
            decision: .patch(
                takeIncomingFields: true,
                updatedAt: matches ? won!.updatedAt : max(version.updatedAt, incoming.updatedAt) + versionStepSeconds,
                deletedAt: deletedAt,
                syncOrder: clocks[.content],
                accepted: matches && won!.accepted
            ),
            layoutSyncOrder: clocks[.layout]
        )
    }

    static func decideTombstone(_ stored: StoredVersion?, deletedAt: Double, nowSeconds: Double) -> TombstoneDecision {
        guard let stored else {
            return .insertPlaceholder(
                updatedAt: max(deletedAt, nowSeconds),
                deletedAt: clampToServerTime(deletedAt, nowSeconds: nowSeconds)
            )
        }
        if stored.deletedAt != nil {
            return .alreadyDeleted
        }
        let clamped = clampToServerTime(deletedAt, nowSeconds: nowSeconds)
        return .tombstone(updatedAt: max(clamped, stored.updatedAt + versionStepSeconds), deletedAt: clamped)
    }

    static func cascadedChildVersion(childUpdatedAt: Double, parentUpdatedAt: Double, parentDeletedAt: Double) -> (updatedAt: Double, deletedAt: Double) {
        (max(childUpdatedAt + versionStepSeconds, parentUpdatedAt), parentDeletedAt)
    }
}
