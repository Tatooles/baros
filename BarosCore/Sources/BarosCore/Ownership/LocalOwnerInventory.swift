import SwiftData

/// Which owners have data on this device. `scans` lists the models it reads,
/// once, so both policies count the same records.
enum LocalOwnerInventory {
    /// The visibility policy: owners with a sync cursor or a record that isn't
    /// deleted. It decides whether someone has signed in here before (Signed-Out
    /// Owner Data) and which owner to restore. A model that fails to fetch is
    /// skipped, so an error can hide an owner but never invent one.
    static func visibleOwners(in context: ModelContext) -> Set<String> {
        Set(scans.flatMap { scan in
            ((try? scan(context)) ?? []).filter { !$0.isDeleted }.compactMap(\.owner)
        })
    }

    /// The bootstrap policy: owners with a sync cursor or any record, deleted
    /// ones included. Unclaimed Local Data may move to an owner only when no
    /// other owner has left a trace here, so a tombstone counts and a failed
    /// fetch throws instead of reading as empty.
    static func ownersIncludingDeleted(in context: ModelContext) throws -> Set<String> {
        Set(try scans.flatMap { try $0(context) }.compactMap(\.owner))
    }

    private typealias Record = (owner: String?, isDeleted: Bool)

    private static let scans: [@Sendable (ModelContext) throws -> [Record]] = [
        { try $0.fetch(FetchDescriptor<SyncCursorState>()).map { ($0.ownerTokenIdentifier, false) } },
        { try $0.fetch(FetchDescriptor<UserSettings>()).map { ($0.syncOwnerTokenIdentifier, $0.isDeleted) } },
        { try $0.fetch(FetchDescriptor<Exercise>()).map { ($0.syncOwnerTokenIdentifier, $0.isDeleted) } },
        { try $0.fetch(FetchDescriptor<WorkoutSession>()).map { ($0.syncOwnerTokenIdentifier, $0.isDeleted) } },
        { try $0.fetch(FetchDescriptor<WorkoutTemplate>()).map { ($0.syncOwnerTokenIdentifier, $0.isDeleted) } },
    ]
}
