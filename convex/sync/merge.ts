// The server's conflict rule for every synced record. Pure, so the same rule
// can be tested directly and mirrored by the client test harness.
//
// 1. Deletes win. A tombstone is terminal: no later upload revives it, and
//    deleting a workout or logged exercise deletes everything under it. A
//    tombstone still takes newer field values, so the last edit anyone made
//    stays on the server and a deleted record can be recovered.
// 2. Field values are last-writer-wins. A current build names the version its
//    edit started from (`baseUpdatedAt`): an edit made after seeing the
//    stored version always replaces it, and any other upload must beat the
//    stored ordering time (`syncOrder`), which never moves backward, so a
//    retry can never win twice. Installed builds send no base; their uploads
//    are judged on an effective time that no client clock can push past the
//    moment the write reached the server. An edit cannot happen after it is
//    uploaded, so a later client timestamp is always a fast clock.
// 3. When the server keeps one version over another, the stored `updatedAt`
//    ends up above the discarded one. Installed builds adopt a pulled record
//    only when its `updatedAt` is greater than their own, so they then adopt
//    the server's choice instead of keeping theirs forever.
// 4. Logged exercises order layout and content separately (#480). An upload
//    that edited both groups carries a time for each, and each is judged on
//    its own. A whole-record edit must beat both clocks and advances both.

// Smallest step that keeps a stored version strictly above the one it beat.
export const versionStepSeconds = 0.001;

export type StoredVersion = {
  // Zero marks a placeholder tombstone: the server got the delete before it
  // ever got the record.
  createdAt?: number;
  updatedAt: number;
  deletedAt: number | null;
  // Milliseconds, assigned by the server when the version was written.
  serverUpdatedAt: number;
  // Conflict-ordering time, kept apart from the updatedAt installed builds
  // compare. Absent on rows written before it existed. On a logged exercise
  // it orders the content fields.
  syncOrder?: number;
  // A logged exercise's ordering time for its layout fields. Absent until a
  // scoped upload is accepted; until then it is `syncOrder`.
  layoutSyncOrder?: number;
  publishedVersions?: number[];
};

export type IncomingVersion = {
  updatedAt: number;
  deletedAt: number | null;
  // Sent by current builds only: the stored updatedAt of the version this
  // edit started from, or null for a record the device has never synced.
  baseUpdatedAt?: number | null;
  // The group the edit at `updatedAt` changed.
  fieldScope?: FieldScope;
  // When the other group was last edited, if that edit is also unsent.
  otherScopeUpdatedAt?: number;
  pendingCreateUpdatedAt?: number;
};

export type UpsertDecision =
  // Store the upload as a new row, live or already deleted.
  | { action: "insert"; updatedAt: number; deletedAt: number | null; syncOrder: number; accepted: boolean }
  // Update the stored row. `takeIncomingFields` says whose field values win;
  // `deletedAt` is the row's resulting deletion, which never goes back to null.
  | {
      action: "patch";
      takeIncomingFields: boolean;
      updatedAt: number;
      deletedAt: number | null;
      // Set when the upload's fields win.
      syncOrder?: number;
      layoutSyncOrder?: number;
      // The upload took effect as sent: its fields and its deletion state.
      accepted: boolean;
    }
  // Keep the stored row unchanged: a duplicate, or an older upload.
  | { action: "ignore" };

export type TombstoneDecision =
  // No row yet: store a placeholder tombstone so a later upload of the record
  // cannot bring it back.
  | { action: "insertPlaceholder"; updatedAt: number; deletedAt: number }
  | { action: "alreadyDeleted" }
  | { action: "tombstone"; updatedAt: number; deletedAt: number };

// When the stored version reached the server, at the latest. The change
// feed's counter can run a little ahead of wall time during a burst of
// writes, so it is capped at now as well.
export function effectiveStoredTime(stored: StoredVersion, nowSeconds = Infinity): number {
  return Math.min(stored.updatedAt, stored.serverUpdatedAt / 1000, nowSeconds);
}

function isPlaceholder(stored: StoredVersion): boolean {
  return stored.createdAt === 0;
}

// The stored version's conflict-ordering time. Rows written before the
// field existed fall back to their effective time.
export function storedSyncOrder(stored: StoredVersion, nowSeconds: number): number {
  return stored.syncOrder ?? effectiveStoredTime(stored, nowSeconds);
}

type FieldScope = "layout" | "content";
type Fields = Record<string, unknown>;

function sameSyncedFields(stored: Fields, fields: Fields): boolean {
  return Object.entries(fields).every(
    ([key, value]) => key === "updatedAt" || syncedContentEquals(stored[key] ?? null, value ?? null),
  );
}

// Only logged exercises have a scope. Keep sync metadata out of both groups.
function loggedExerciseFields(fields: Fields): Record<FieldScope, Fields> {
  const { clientId, createdAt, updatedAt, deletedAt, orderIndex, supersetGroupID, ...content } = fields;
  return { layout: { orderIndex, supersetGroupID }, content };
}

// 1.5.1 could pull while a create was pending. It copied the published
// updatedAt, which can advance independently of either conflict clock.
const maxPublishedVersions = 64;

export function publishedVersions(stored: StoredVersion, patch: { updatedAt: number; syncOrder?: number }) {
  const content = patch.syncOrder ?? stored.syncOrder ?? effectiveStoredTime(stored);
  if (patch.updatedAt <= content) return undefined;
  // Record the new version now. A delete can replace it before the next upload.
  const versions = new Set([...(stored.publishedVersions ?? []), stored.updatedAt, patch.updatedAt]);
  return [...versions].filter(time => time > content).slice(-maxPublishedVersions);
}

// History in 1.5.1 could edit only notes. A reorder can carry an unsent
// note at its original time, unless that timestamp could be from a pull.
function pendingNoteTime(stored: StoredVersion, incoming: IncomingVersion, content: number) {
  const time = incoming.pendingCreateUpdatedAt;
  if (time === undefined || !(time > content + sameTimeToleranceSeconds && time < incoming.updatedAt)) return;
  const versions = stored.publishedVersions ?? [];
  if (versions.length === maxPublishedVersions && time <= versions[0]) return;
  if (sameTime(stored.updatedAt, time) || versions.some(version => sameTime(version, time))) return;
  return time;
}

// The unsent edit to the group the upload's scope leaves out, if it beats that
// group's clock. `order` is the group's new ordering time.
function winningOtherEdit(
  stored: StoredVersion,
  incoming: IncomingVersion,
  other: FieldScope,
  groups: Record<FieldScope, Fields>,
  clocks: Record<FieldScope, number>,
  nowSeconds: number,
): { fields: Fields; order: number } | undefined {
  if (incoming.otherScopeUpdatedAt !== undefined) {
    const edit = { ...incoming, updatedAt: incoming.otherScopeUpdatedAt };
    const group = { ...stored, syncOrder: clocks[other] };
    if (!incomingFieldsWin(group, edit, nowSeconds)) return;
    return { fields: groups[other], order: nextSyncOrder(group, edit, nowSeconds) };
  }
  const noteTime = other === "content" ? pendingNoteTime(stored, incoming, clocks.content) : undefined;
  return noteTime === undefined ? undefined : { fields: { notes: groups.content.notes }, order: noteTime };
}

export function mergeUpload(
  stored: (StoredVersion & Fields) | null,
  incoming: IncomingVersion & Fields,
  context: { nowSeconds: number; parentDeletedAt: number | null },
): { fields: Fields; decision: UpsertDecision } {
  // None of these four are stored. Inserts and placeholder tombstones need
  // the full row. A null base still allows a scoped edit.
  const { baseUpdatedAt, fieldScope, otherScopeUpdatedAt, pendingCreateUpdatedAt, ...fields } = incoming;
  const scope = stored && !isPlaceholder(stored) && baseUpdatedAt !== undefined ? fieldScope : undefined;
  if (!stored || (!scope && stored.layoutSyncOrder === undefined)) {
    const sameContent = stored !== null && sameSyncedFields(stored, fields);
    return { fields, decision: decideUpsert(stored, incoming, { ...context, sameContent }) };
  }

  const content = storedSyncOrder(stored, context.nowSeconds);
  const clocks = { content, layout: stored.layoutSyncOrder ?? content };
  if (!scope) {
    const syncOrder = Math.max(clocks.content, clocks.layout);
    const sameContent = sameSyncedFields(stored, fields);
    const decision = decideUpsert({ ...stored, syncOrder }, incoming, { ...context, sameContent });
    return {
      fields,
      decision: decision.action === "patch" ? { ...decision, layoutSyncOrder: decision.syncOrder } : decision,
    };
  }

  const groups = loggedExerciseFields(fields);
  // Even matching fields can advance one clock at the other group's timestamp.
  const advancesScope = incoming.updatedAt > clocks[scope];
  const decision = decideUpsert({ ...stored, syncOrder: clocks[scope] }, incoming, {
    ...context,
    sameContent: !advancesScope && sameSyncedFields(stored, groups[scope]),
  });
  const patch = decision.action === "patch" ? decision : undefined;
  const won = patch?.syncOrder !== undefined;
  const other = scope === "layout" ? "content" : "layout";
  const otherEdit = winningOtherEdit(stored, incoming, other, groups, clocks, context.nowSeconds);
  if (!won && otherEdit === undefined) return { fields: groups[scope], decision };

  // Either edit can win without the other. If the device lacks any part of
  // the result, make the merged row newer so it gets pulled.
  const written = { ...(won ? groups[scope] : {}), ...otherEdit?.fields };
  const merged = { ...stored, ...written };
  const matches = won && sameSyncedFields(merged, { ...groups.layout, ...groups.content });
  const order = {
    ...clocks,
    ...(won ? { [scope]: patch.syncOrder } : {}),
    ...(otherEdit ? { [other]: otherEdit.order } : {}),
  };
  return {
    fields: written,
    decision: {
      action: "patch",
      takeIncomingFields: true,
      accepted: matches && patch.accepted,
      updatedAt: matches ? patch.updatedAt : Math.max(stored.updatedAt, incoming.updatedAt) + versionStepSeconds,
      deletedAt: patch ? patch.deletedAt : stored.deletedAt,
      syncOrder: order.content,
      layoutSyncOrder: order.layout,
    },
  };
}

// The ordering time an accepted upload gives the row: its own, and never
// below the version it replaced.
export function nextSyncOrder(
  stored: StoredVersion | null,
  incoming: IncomingVersion,
  nowSeconds: number,
): number {
  const own =
    incoming.baseUpdatedAt !== undefined
      ? incoming.updatedAt
      : effectiveIncomingTime(incoming, nowSeconds);
  return stored === null ? own : Math.max(own, storedSyncOrder(stored, nowSeconds) + versionStepSeconds);
}

export function effectiveIncomingTime(incoming: IncomingVersion, nowSeconds: number): number {
  return Math.min(incoming.updatedAt, nowSeconds);
}

export function clampToServerTime(timestamp: number, nowSeconds: number): number {
  return Math.min(timestamp, nowSeconds);
}

// A timestamp survives the app's Date round trip only to about a microsecond.
const sameTimeToleranceSeconds = 1e-6;

function sameTime(lhs: number, rhs: number): boolean {
  return Math.abs(lhs - rhs) <= sameTimeToleranceSeconds;
}

// Whether the upload's field values replace the stored ones.
export function incomingFieldsWin(
  stored: StoredVersion,
  incoming: IncomingVersion,
  nowSeconds: number,
): boolean {
  if (incoming.baseUpdatedAt !== undefined) {
    // A current build. An edit made after seeing the stored version replaces
    // it, whatever the clocks say.
    if (incoming.baseUpdatedAt !== null) {
      if (incoming.baseUpdatedAt >= stored.updatedAt - sameTimeToleranceSeconds) {
        return true;
      }
      // Current builds stamp every edit above the version it started from, so
      // an upload stamped at or below its base re-sends that version with no
      // edit of its own. It cannot replace a newer one, however late it arrives.
      if (incoming.updatedAt <= incoming.baseUpdatedAt + sameTimeToleranceSeconds) {
        return false;
      }
    }
    // Otherwise it was concurrent, or it is a retry. Every accepted upload
    // left the ordering time at or above its own stamp, so a retry, however
    // late, never wins again.
    return incoming.updatedAt > storedSyncOrder(stored, nowSeconds);
  }
  // An installed build. A timestamp ahead of server time is credited with its arrival only when
  // it is also ahead of the stored version on its own clock. Every upload the
  // server has processed left the stored timestamp at or above its own, so a
  // retry cannot win a second time while its stamp is still ahead.
  if (incoming.updatedAt > nowSeconds && incoming.updatedAt <= stored.updatedAt) {
    return false;
  }
  const incomingTime = effectiveIncomingTime(incoming, nowSeconds);
  const storedTime = effectiveStoredTime(stored, nowSeconds);
  if (incomingTime !== storedTime) {
    return incomingTime > storedTime;
  }
  // Same effective time, as with an edit in the same millisecond as the
  // version it replaced: the raw timestamp decides.
  return incoming.updatedAt > stored.updatedAt;
}

export function decideUpsert(
  stored: StoredVersion | null,
  incoming: IncomingVersion,
  context: {
    nowSeconds: number;
    // True when the upload's synced fields equal the stored ones.
    sameContent: boolean;
    // Set when the record's workout or logged exercise is already deleted.
    parentDeletedAt: number | null;
  },
): UpsertDecision {
  const { nowSeconds, sameContent, parentDeletedAt } = context;
  const uploaderHoldsLive = incoming.deletedAt === null;
  const requestedDeletedAt = incoming.deletedAt ?? parentDeletedAt;
  // A device that still shows the record live must be outranked to adopt the
  // delete; a device that sent the delete already has it.
  const deletionVersion = (base: number) =>
    uploaderHoldsLive ? base + versionStepSeconds : base;

  const syncOrder = nextSyncOrder(stored, incoming, nowSeconds);

  if (stored === null) {
    if (requestedDeletedAt === null) {
      return { action: "insert", updatedAt: incoming.updatedAt, deletedAt: null, syncOrder, accepted: true };
    }
    return {
      action: "insert",
      updatedAt: deletionVersion(incoming.updatedAt),
      deletedAt: clampToServerTime(requestedDeletedAt, nowSeconds),
      syncOrder,
      accepted: !uploaderHoldsLive,
    };
  }

  if (stored.deletedAt === null && requestedDeletedAt === null && sameContent && sameTime(incoming.updatedAt, stored.updatedAt)) {
    // A retry of the stored version.
    return { action: "ignore" };
  }
  const fieldsWin = incomingFieldsWin(stored, incoming, nowSeconds);

  if (stored.deletedAt !== null) {
    if (fieldsWin || isPlaceholder(stored)) {
      return {
        action: "patch",
        takeIncomingFields: true,
        updatedAt: Math.max(deletionVersion(incoming.updatedAt), stored.updatedAt + versionStepSeconds),
        deletedAt: stored.deletedAt,
        syncOrder,
        accepted: !uploaderHoldsLive,
      };
    }
    if (uploaderHoldsLive && incoming.updatedAt >= stored.updatedAt) {
      return {
        action: "patch",
        takeIncomingFields: false,
        updatedAt: incoming.updatedAt + versionStepSeconds,
        deletedAt: stored.deletedAt,
        accepted: false,
      };
    }
    return { action: "ignore" };
  }

  if (requestedDeletedAt !== null) {
    const inherited = uploaderHoldsLive;
    return {
      action: "patch",
      takeIncomingFields: fieldsWin,
      updatedAt: Math.max(stored.updatedAt + versionStepSeconds, deletionVersion(incoming.updatedAt)),
      deletedAt: clampToServerTime(requestedDeletedAt, nowSeconds),
      syncOrder: fieldsWin ? syncOrder : undefined,
      accepted: !inherited && fieldsWin,
    };
  }

  if (fieldsWin) {
    return {
      action: "patch",
      takeIncomingFields: true,
      updatedAt: Math.max(incoming.updatedAt, stored.updatedAt + versionStepSeconds),
      deletedAt: null,
      syncOrder,
      accepted: true,
    };
  }
  if (incoming.updatedAt < stored.updatedAt) {
    return { action: "ignore" };
  }
  return {
    action: "patch",
    takeIncomingFields: false,
    // Same content means the uploader already shows the kept version.
    updatedAt: sameContent ? incoming.updatedAt : incoming.updatedAt + versionStepSeconds,
    deletedAt: null,
    accepted: false,
  };
}

export function decideTombstone(
  stored: StoredVersion | null,
  deletedAt: number,
  nowSeconds: number,
): TombstoneDecision {
  if (stored === null) {
    // Versioned at the delete's own stamp, and at least its arrival, so a
    // device still holding the record adopts the delete. A current build
    // stamps a delete above the version it replaced, even from a fast clock.
    return {
      action: "insertPlaceholder",
      updatedAt: Math.max(deletedAt, nowSeconds),
      deletedAt: clampToServerTime(deletedAt, nowSeconds),
    };
  }
  if (stored.deletedAt !== null) {
    return { action: "alreadyDeleted" };
  }
  const clampedDeletedAt = clampToServerTime(deletedAt, nowSeconds);
  return {
    action: "tombstone",
    deletedAt: clampedDeletedAt,
    updatedAt: Math.max(clampedDeletedAt, stored.updatedAt + versionStepSeconds),
  };
}

// Child rows inherit a parent's deletion with a version above their own.
export function cascadedChildVersion(
  child: { updatedAt: number },
  parent: { updatedAt: number; deletedAt: number },
): { updatedAt: number; deletedAt: number } {
  return {
    deletedAt: parent.deletedAt,
    updatedAt: Math.max(child.updatedAt + versionStepSeconds, parent.updatedAt),
  };
}

export function syncedContentEquals(lhs: unknown, rhs: unknown): boolean {
  if (lhs === rhs) return true;
  if (lhs === null || rhs === null || typeof lhs !== "object" || typeof rhs !== "object") {
    return false;
  }
  if (Array.isArray(lhs) !== Array.isArray(rhs)) return false;
  if (Array.isArray(lhs) && Array.isArray(rhs)) {
    return lhs.length === rhs.length && lhs.every((value, index) => syncedContentEquals(value, rhs[index]));
  }
  const lhsRecord = lhs as Record<string, unknown>;
  const rhsRecord = rhs as Record<string, unknown>;
  const keys = new Set([...Object.keys(lhsRecord), ...Object.keys(rhsRecord)]);
  for (const key of keys) {
    if (!syncedContentEquals(lhsRecord[key] ?? null, rhsRecord[key] ?? null)) return false;
  }
  return true;
}
