import Foundation
import SwiftData

public struct PreviousSetsCacheSaveChanges {
    public let insertedIDs: Set<PersistentIdentifier>
    public let updatedIDs: Set<PersistentIdentifier>
    public let deletedIDs: Set<PersistentIdentifier>
    public let invalidatedAllIdentifiers: Bool

    public var containsOnlySyncBookkeeping: Bool {
        guard !invalidatedAllIdentifiers else { return false }
        let identifiers = insertedIDs.union(updatedIDs).union(deletedIDs)
        guard !identifiers.isEmpty else { return false }
        return identifiers.allSatisfy {
            $0.entityName == String(describing: SyncOutboxEntry.self)
                || $0.entityName == String(describing: SyncCursorState.self)
        }
    }

    public init(notification: Notification) {
        insertedIDs = Self.identifiers(for: .insertedIdentifiers, in: notification)
        updatedIDs = Self.identifiers(for: .updatedIdentifiers, in: notification)
        deletedIDs = Self.identifiers(for: .deletedIdentifiers, in: notification)
        invalidatedAllIdentifiers = notification.userInfo?[
            ModelContext.NotificationKey.invalidatedAllIdentifiers.rawValue
        ] as? Bool ?? false
    }

    private static func identifiers(
        for key: ModelContext.NotificationKey,
        in notification: Notification
    ) -> Set<PersistentIdentifier> {
        let value = notification.userInfo?[key.rawValue]
        if let identifiers = value as? Set<PersistentIdentifier> {
            return identifiers
        }
        if let identifiers = value as? [PersistentIdentifier] {
            return Set(identifiers)
        }
        return []
    }
}
