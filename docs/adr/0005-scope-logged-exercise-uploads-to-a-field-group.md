# Order exercise layout and content independently

An offline reorder must preserve another device’s newer note (#480). Keep layout (`orderIndex` and `supersetGroupID`) on the exercise so installed builds can still send whole records. Convex compares layout edits against `layoutSyncOrder` and content edits against `syncOrder`. A whole-record upload, including a queued edit to both groups, competes against both clocks.

After a lost create reply, History in 1.5.1 could edit a note or download one while the create remained queued. If the next edit is a reorder, Baros sends the previous timestamp (`pendingCreateUpdatedAt`) so the note can compete at its original time even if the reorder loses.

A download copied the server’s row timestamp, which can differ from both clocks. Convex remembers up to 64 published timestamps newer than the content clock, including across deletion and recovery. A match or a timestamp older than a full list favors the server note. This bounds storage at the cost of skipping an indistinguishable legacy edit.
