// Works out how to repair production from a backup, for scripts/restore-convex-backup.mjs.
// Never deployed: the double-dot file name keeps it out of the bundle.
//
// It starts from the current data and changes only the damaged rows, because importing the backup
// itself would drop everything synced since. What it does to a row follows from what phones do
// with it (sync/merge.ts, and SyncPullRule.swift in the app):
//
// - Vanished: in the backup, but gone without a tombstone. Phones never heard of it and may hold a
//   newer copy, so it goes back exactly as it was and no phone downloads it again.
// - Changed: live in both, with different content. With `undoChanges` it gets the backup's content
//   and times above every version seen, so phones download it and a late upload can't beat it.
// - Deleted: live in the backup, a tombstone now. With `undoDeletions` it comes back as a copy
//   under a new id with everything under it, because phones delete the old id again. The
//   tombstone stays.
//
// Accounts being deleted, or already deleted, are never brought back.

import { cascadedChildVersion, syncedContentEquals, versionStepSeconds } from "./sync/merge.ts";

export type Row = Record<string, any>;
export type Tables = Record<string, Row[]>;
export type RestoreOptions = {
  undoChanges?: boolean;
  undoDeletions?: boolean;
  // Accounts to leave alone, such as ones Clerk no longer has.
  skipOwners?: Iterable<string>;
  nowMs: number;
  newId: () => string;
};
export type TableCounts = { vanished: number; changed: number; deleted: number };
export type RestorePlan = {
  tables: Tables;
  // What was found, whether or not the options ask for it to be undone.
  found: Record<string, TableCounts>;
  // Accounts with data in the backup and none now. Either the damage took it all, or the account
  // was deleted and its marker is gone too, so check them in Clerk.
  ownersWithNothingLeft: string[];
};

// Parents come before their children, and exercises before what refers to them.
export const syncedTables = [
  "exercises",
  "workoutSessions",
  "loggedExercises",
  "loggedSets",
  "workoutTemplates",
  "userSettings",
] as const;
type SyncedTable = (typeof syncedTables)[number];

const parentOf: Partial<Record<SyncedTable, { table: SyncedTable; field: string }>> = {
  loggedExercises: { table: "workoutSessions", field: "sessionClientId" },
  loggedSets: { table: "loggedExercises", field: "loggedExerciseClientId" },
};

const versionFields = [
  "_id",
  "_creationTime",
  "createdAt",
  "updatedAt",
  "deletedAt",
  "serverUpdatedAt",
  "syncOrder",
  "layoutSyncOrder",
  "publishedVersions",
];

function contentOf(row: Row): Row {
  return Object.fromEntries(Object.entries(row).filter(([field]) => !versionFields.includes(field)));
}

export function planRestore(backup: Tables, current: Tables, options: RestoreOptions): RestorePlan {
  const key = (table: string, owner: string, clientId: string) => JSON.stringify([table, owner, clientId]);
  const skipped = new Set(options.skipOwners ?? []);
  for (const marker of current.accountDeletionMarkers) {
    // A deletion that only started may still be cancelled, and has removed nothing yet.
    if (marker.phaseRaw !== "started") skipped.add(marker.ownerTokenIdentifier);
  }

  // The change feed gives every written row of an account its own, higher version.
  const lastVersion = new Map<string, number>();
  const ownersNow = new Set<string>();
  for (const table of syncedTables) {
    for (const row of [...backup[table], ...current[table]]) {
      const owner = row.ownerTokenIdentifier;
      lastVersion.set(owner, Math.max(lastVersion.get(owner) ?? options.nowMs, row.serverUpdatedAt));
    }
    for (const row of current[table]) ownersNow.add(row.ownerTokenIdentifier);
  }
  const nextVersion = (owner: string) => {
    const version = lastVersion.get(owner)! + 1;
    lastVersion.set(owner, version);
    return version;
  };

  // Times that beat every version a phone can hold or send of these rows.
  const newest = (...rows: Row[]) => {
    const seen = rows.flatMap((row) => [row.updatedAt, row.syncOrder ?? 0, row.layoutSyncOrder ?? 0]);
    const time = Math.max(options.nowMs / 1000, ...seen.map((value) => value + versionStepSeconds));
    const hasLayout = rows.some((row) => row.layoutSyncOrder !== undefined);
    return {
      updatedAt: time,
      syncOrder: time,
      ...(hasLayout ? { layoutSyncOrder: time } : {}),
      serverUpdatedAt: nextVersion(rows[0].ownerTokenIdentifier),
    };
  };

  const tables: Tables = { ...current };
  const found: Record<string, TableCounts> = {};
  const newIds = new Map<string, string>();
  const result = new Map<string, Row>();

  for (const table of syncedTables) {
    const counts = { vanished: 0, changed: 0, deleted: 0 };
    found[table] = counts;
    const now = new Map(current[table].map((row) => [key(table, row.ownerTokenIdentifier, row.clientId), row]));
    if (now.size !== current[table].length) throw new Error(`Two current ${table} rows share an account and id.`);
    const copies: Row[] = [];
    const parent = parentOf[table];
    const settingsOwners = new Set(
      table === "userSettings" ? current[table].map((row) => row.ownerTokenIdentifier) : [],
    );

    for (const old of backup[table]) {
      const owner = old.ownerTokenIdentifier;
      if (skipped.has(owner)) continue;
      const rowKey = key(table, owner, old.clientId);
      const row = now.get(rowKey);
      const parentKey = parent && key(parent.table, owner, old[parent.field]);
      const newParentId = parentKey && newIds.get(parentKey);
      const copyUnderNewId = (source: Row) => {
        const { _id, _creationTime, layoutSyncOrder, publishedVersions, ...fields } = source;
        const clientId = options.newId();
        newIds.set(rowKey, clientId);
        const { layoutSyncOrder: _layout, ...times } = newest(source);
        copies.push({ ...fields, ...times, clientId, ...(newParentId ? { [parent!.field]: newParentId } : {}) });
      };

      if (row === undefined) {
        // A phone recreates missing settings under another id, and an account needs only one row.
        if (settingsOwners.has(owner)) continue;
        counts.vanished += 1;
        if (newParentId && old.deletedAt === null) {
          copyUnderNewId(old);
          continue;
        }
        const parentRow = parentKey === undefined ? undefined : result.get(parentKey);
        // Its workout or logged exercise was deleted since, so it would have been too.
        now.set(rowKey, old.deletedAt === null && parentRow && parentRow.deletedAt !== null
          ? { ...old, ...cascadedChildVersion(old as { updatedAt: number }, parentRow as any), serverUpdatedAt: nextVersion(owner) }
          : old);
      } else if (old.deletedAt !== null) {
        // Deletes win: a row that was already deleted stays as it is now.
      } else if (row.deletedAt !== null) {
        if (table === "userSettings") continue;
        counts.deleted += 1;
        if (options.undoDeletions) copyUnderNewId(old);
      } else {
        const changed = !syncedContentEquals(contentOf(old), contentOf(row));
        if (changed) counts.changed += 1;
        if (newParentId) {
          // Live under a deleted parent, which the apps hide: it moves to the parent's copy.
          copyUnderNewId(options.undoChanges ? old : row);
          const parentRow = result.get(parentKey!) as any;
          now.set(rowKey, { ...row, ...cascadedChildVersion(row as { updatedAt: number }, parentRow), serverUpdatedAt: nextVersion(owner) });
        } else if (changed && options.undoChanges) {
          const { publishedVersions, ...fields } = old;
          now.set(rowKey, { ...fields, _id: row._id, _creationTime: row._creationTime, ...newest(row, old) });
        }
      }
    }
    for (const [rowKey, row] of now) result.set(rowKey, row);
    tables[table] = [...now.values(), ...copies];
  }

  // Point history and templates at the copies of deleted library exercises.
  const newExerciseId = (row: Row, id: string | null) =>
    id === null ? undefined : newIds.get(key("exercises", row.ownerTokenIdentifier, id));
  const written = (row: Row, fields: Row) =>
    row.deletedAt === null ? { ...row, ...fields, publishedVersions: undefined, ...newest(row) } : row;
  tables.loggedExercises = tables.loggedExercises.map((row) => {
    const exerciseClientId = newExerciseId(row, row.exerciseClientId);
    return exerciseClientId === undefined ? row : written(row, { exerciseClientId });
  });
  tables.workoutTemplates = tables.workoutTemplates.map((row) => {
    if (!row.entries.some((entry: Row) => newExerciseId(row, entry.exerciseClientId))) return row;
    return written(row, {
      entries: row.entries.map((entry: Row) => ({
        ...entry,
        exerciseClientId: newExerciseId(row, entry.exerciseClientId) ?? entry.exerciseClientId,
      })),
    });
  });

  const loggedRepairs = new Set(current.syncRepairLog.map((row) => row._id));
  tables.syncRepairLog = [
    ...current.syncRepairLog,
    ...backup.syncRepairLog.filter((row) => !loggedRepairs.has(row._id)),
  ];

  const ownersBefore = new Set(syncedTables.flatMap((table) => backup[table].map((row) => row.ownerTokenIdentifier)));
  return {
    tables,
    found,
    ownersWithNothingLeft: [...ownersBefore].filter((owner) => !skipped.has(owner) && !ownersNow.has(owner)),
  };
}

// One line of a table's documents.jsonl. A backup ZIP tells floats from integers by their decimal
// point, and every number in the schema is a float, so `90` must be written `90.0`.
export function documentLine(row: Row): string {
  const rawJSON = (JSON as any).rawJSON as (text: string) => unknown;
  return `${JSON.stringify(row, (_, value) => (Number.isInteger(value) ? rawJSON(value.toFixed(1)) : value))}\n`;
}
