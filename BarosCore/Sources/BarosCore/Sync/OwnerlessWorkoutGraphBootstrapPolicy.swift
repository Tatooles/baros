import SwiftData

enum OwnerlessWorkoutGraphBootstrapPolicy {
    static func canBootstrap(ownerTokenIdentifier: String, context: ModelContext) throws -> Bool {
        try LocalOwnerInventory.ownersIncludingDeleted(in: context).isSubset(of: [ownerTokenIdentifier])
    }
}
