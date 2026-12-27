# Order exercise layout and content independently

An offline reorder must preserve another device’s newer note (#480). Keep layout (`orderIndex` and `supersetGroupID`) on the exercise so installed builds can still send whole records. Convex compares layout edits against `layoutSyncOrder` and content edits against `syncOrder`. A whole-record upload competes against both clocks.

One outbox entry can hold edits to both groups. It keeps the scope of the later edit and the time of the earlier one (`otherScopeUpdatedAt`), and Convex judges each group at its own time. Sending the whole record at the later time instead would drop a note because another device had only reordered, or put an old note back over a newer one.

After a lost create reply, History in 1.5.1 could edit a note or download one while the create remained queued. If the next edit is a reorder, Baros sends the previous timestamp (`pendingCreateUpdatedAt`) so the note can compete at its original time even if the reorder loses.

A download copied the server’s row timestamp, which can differ from both clocks. Convex remembers up to 64 published timestamps newer than the content clock, including across deletion and recovery. A match or a timestamp older than a full list favors the server note. This bounds storage at the cost of skipping an indistinguishable legacy edit.
