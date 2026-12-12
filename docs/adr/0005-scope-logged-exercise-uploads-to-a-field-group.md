# Scope logged-exercise uploads to a field group

A logged exercise's fields form two groups: layout (`orderIndex`, `supersetGroupID`) and content (everything else, such as the note). When an edit changes only one group, current builds name it in the upload (`fieldScope`). The server then orders that upload against the group's own conflict time and writes only that group, so a reorder from an offline device can't replace another device's newer note, and a note edit can't replace a newer reorder (#480). We chose this over moving order and grouping onto the workout because installed builds keep sending whole records with `orderIndex` on each logged exercise. A narrower record would need two copies of the layout kept in step.

The server orders layout separately with `layoutSyncOrder`. Edits to both groups in one outbox entry still send a whole record.

After a lost create reply, 1.5.1 could edit a note or pull a remote layout while the create was still pending. On the first scoped edit Baros sends the prior local timestamp (`pendingCreateUpdatedAt`). A reorder can then carry the pending note at its original time even if the reorder loses. History in 1.5.1 couldn't edit layout, so a note upload never replays layout.

The older app copied the published `updatedAt`, which can differ from both conflict clocks. Convex keeps up to 64 published row timestamps newer than the content clock. Recording each version on upload lets a later retry recognize it even if the workout has since been deleted and its notes are needed for recovery. This metadata stays on the server. A matching timestamp, or one too old to distinguish once the list fills, favors the server note. A genuine legacy edit in that ambiguous range can be skipped.
