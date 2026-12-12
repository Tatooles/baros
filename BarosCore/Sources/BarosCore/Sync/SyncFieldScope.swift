import Foundation

/// The one field group of a logged exercise that an update changed. The
/// upload names it, and the server writes only that group, so a reorder can't
/// replace another device's newer note, nor a note edit a newer reorder
/// (`convex/sync/merge.ts`, `FieldScope`). An update without a scope sends the
/// whole record.
enum SyncFieldScope: String {
    /// Order and superset grouping.
    case layout
    /// Every other field, such as the note.
    case content

    /// The scope covering two updates of one record: the shared group, or nil
    /// (the whole record) when either changed the whole record or they differ.
    static func merging(_ lhs: SyncFieldScope?, _ rhs: SyncFieldScope?) -> SyncFieldScope? {
        lhs == rhs ? lhs : nil
    }
}
