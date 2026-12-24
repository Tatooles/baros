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
// - Deleted: a tombstone now, and not one in the backup. With `undoDeletions` it comes back as a
//   copy under a new id with everything under it, because phones delete the old id again. That
//   includes what was added since the backup, and the content is the latest, which a tombstone
//   keeps, unless `undoChanges` asks for the backup's. The tombstone stays.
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
  // Logged exercises that lost their link to a library exercise neither export has.
  clearedExerciseLinks: number;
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

// The server's tombstone for a record it didn't have when a phone deleted it (convex/sync.ts). It
// holds no content and no link to a parent.
function isPlaceholder(row: Row): boolean {
  return row.deletedAt !== null && row.createdAt === 0;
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
  const parentKeyOf = (table: SyncedTable, row: Row) => {
    const parent = parentOf[table];
    return parent && key(parent.table, row.ownerTokenIdentifier, row[parent.field]);
  };
  // Whether the apps show a row's logged exercise or workout, so would show the row too.
  const parentShows = (table: SyncedTable, row: Row): boolean => {
    const parentKey = parentKeyOf(table, row);
    if (parentKey === undefined) return true;
    const parentRow = result.get(parentKey);
    return parentRow?.deletedAt === null && parentShows(parentOf[table]!.table, parentRow);
  };

  for (const table of syncedTables) {
    const counts = { vanished: 0, changed: 0, deleted: 0 };
    found[table] = counts;
    const now = new Map(current[table].map((row) => [key(table, row.ownerTokenIdentifier, row.clientId), row]));
    if (now.size !== current[table].length) throw new Error(`Two current ${table} rows share an account and id.`);
    const copies: Row[] = [];
    const parent = parentOf[table];
    const inBackup = new Set(backup[table].map((row) => key(table, row.ownerTokenIdentifier, row.clientId)));
    const settingsOwners = new Set(
      table === "userSettings" ? current[table].map((row) => row.ownerTokenIdentifier) : [],
    );

    const newParentIdOf = (row: Row) => {
      const parentKey = parentKeyOf(table, row);
      return parentKey && newIds.get(parentKey);
    };
    const copyUnderNewId = (source: Row) => {
      const { _id, _creationTime, layoutSyncOrder, publishedVersions, ...fields } = source;
      const clientId = options.newId();
      newIds.set(key(table, source.ownerTokenIdentifier, source.clientId), clientId);
      const { layoutSyncOrder: _layout, ...times } = newest(source);
      const newParentId = newParentIdOf(source);
      copies.push({ ...fields, ...times, deletedAt: null, clientId, ...(newParentId ? { [parent!.field]: newParentId } : {}) });
    };
    // `source` is the version of the deleted `row` to bring back.
    const undoDeletion = (row: Row, source: Row) => {
      counts.deleted += 1;
      if (options.undoDeletions && (newParentIdOf(source) || parentShows(table, source))) copyUnderNewId(source);
    };
    // A live `row` whose parent in `source` was copied moves to that copy.
    const moveToCopy = (row: Row, source: Row) => {
      copyUnderNewId(source);
      // The parent has no tombstone when it vanished under a deleted workout.
      const seconds = options.nowMs / 1000;
      const parentRow = (result.get(parentKeyOf(table, source)!) ?? { updatedAt: seconds, deletedAt: seconds }) as any;
      now.set(key(table, row.ownerTokenIdentifier, row.clientId), {
        ...row,
        ...cascadedChildVersion(row as { updatedAt: number }, parentRow),
        serverUpdatedAt: nextVersion(row.ownerTokenIdentifier),
      });
    };

    for (const old of backup[table]) {
      const owner = old.ownerTokenIdentifier;
      if (skipped.has(owner)) continue;
      const rowKey = key(table, owner, old.clientId);
      const row = now.get(rowKey);

      if (row === undefined) {
        // A phone recreates missing settings under another id, and an account needs only one row.
        if (settingsOwners.has(owner)) continue;
        counts.vanished += 1;
        if (newParentIdOf(old) && old.deletedAt === null) {
          copyUnderNewId(old);
          continue;
        }
        const parentKey = parentKeyOf(table, old);
        const parentRow = parentKey === undefined ? undefined : result.get(parentKey);
        // Its workout or logged exercise was deleted since, so it would have been too.
        now.set(rowKey, old.deletedAt === null && parentRow && parentRow.deletedAt !== null
          ? { ...old, ...cascadedChildVersion(old as { updatedAt: number }, parentRow as any), serverUpdatedAt: nextVersion(owner) }
          : old);
        continue;
      }
      // Deletes win: a row that was already deleted stays as it is now.
      if (old.deletedAt !== null) continue;
      if (row.deletedAt !== null && table === "userSettings") continue;
      const changed = !isPlaceholder(row) && !syncedContentEquals(contentOf(old), contentOf(row));
      if (changed) counts.changed += 1;
      const source = options.undoChanges || isPlaceholder(row) ? old : row;
      if (row.deletedAt !== null) {
        undoDeletion(row, source);
      } else if (newParentIdOf(source)) {
        moveToCopy(row, source);
      } else if (changed && options.undoChanges) {
        const { publishedVersions, ...fields } = old;
        // Its old workout or logged exercise may stay deleted. Going back there would hide it.
        if (parent && !parentShows(table, old)) fields[parent.field] = row[parent.field];
        now.set(rowKey, { ...fields, _id: row._id, _creationTime: row._creationTime, ...newest(row, old) });
      }
    }

    // Rows added since the backup only change with a deletion.
    for (const row of current[table]) {
      if (table === "userSettings" || skipped.has(row.ownerTokenIdentifier)) continue;
      if (inBackup.has(key(table, row.ownerTokenIdentifier, row.clientId))) continue;
      if (row.deletedAt === null) {
        if (newParentIdOf(row)) moveToCopy(row, row);
      } else if (!isPlaceholder(row)) {
        undoDeletion(row, row);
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

  // A library exercise added since the backup that vanished can't be put back. A new phone can't
  // download history that links to it, so the link goes and the saved name stays. The version
  // doesn't change, so phones that still have the exercise keep their link.
  const library = new Set(tables.exercises.map((row) => key("exercises", row.ownerTokenIdentifier, row.clientId)));
  let clearedExerciseLinks = 0;
  tables.loggedExercises = tables.loggedExercises.map((row) => {
    const owner = row.ownerTokenIdentifier;
    if (row.deletedAt !== null || row.exerciseClientId === null || skipped.has(owner)) return row;
    if (library.has(key("exercises", owner, row.exerciseClientId))) return row;
    clearedExerciseLinks += 1;
    return { ...row, exerciseClientId: null };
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
    clearedExerciseLinks,
  };
}

// One line of a table's documents.jsonl. A backup ZIP tells floats from integers by their decimal
// point, and every number in the schema is a float, so `90` must be written `90.0`.
export function documentLine(row: Row): string {
  const rawJSON = (JSON as any).rawJSON as (text: string) => unknown;
  return `${JSON.stringify(row, (_, value) => (Number.isInteger(value) ? rawJSON(value.toFixed(1)) : value))}\n`;
}
