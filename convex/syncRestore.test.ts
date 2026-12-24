import { convexTest } from "convex-test";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import schema from "./schema";
import { documentLine, planRestore, type RestoreOptions, type Row, type Tables } from "./syncRestore.plan";
import { Fleet, owner, visibleState, type ConvexHarness, type SimDevice } from "./syncSim/fleet.sim";

declare global {
  interface ImportMeta {
    glob(pattern: string): Record<string, () => Promise<any>>;
  }
}

const modules = import.meta.glob("./**/*.{ts,js}");
const tableNames = Object.keys(schema.tables);
const ownerTokenIdentifier = owner.tokenIdentifier;

beforeEach(() => void vi.useFakeTimers({ toFake: ["Date"] }));
afterEach(() => void vi.useRealTimers());

async function exportTables(t: ConvexHarness): Promise<Tables> {
  return await t.run(async (ctx) => {
    const tables: Tables = {};
    for (const table of tableNames) tables[table] = (await ctx.db.query(table).collect()) as Row[];
    return tables;
  });
}

// What `convex import --replace-all` does.
async function importTables(t: ConvexHarness, tables: Tables): Promise<void> {
  await t.run(async (ctx) => {
    const db = ctx.db as any;
    for (const table of tableNames) {
      for (const row of await db.query(table).collect()) await db.delete(row._id);
      for (const { _id, _creationTime, ...row } of tables[table]) await db.insert(table, row);
    }
  });
}

let ids = 0;
function restore(backup: Tables, current: Tables, options: Partial<RestoreOptions> = {}) {
  return planRestore(backup, current, { nowMs: Date.now(), newId: () => `copy-${++ids}`, ...options });
}

// Three phones with a shared history, in sync, and a backup of it.
async function phonesWithBackup(seed: number) {
  const t = convexTest(schema, modules) as unknown as ConvexHarness;
  const fleet = new Fleet(t, {
    seed,
    devices: [
      { rule: "current", clock: "honest" },
      { rule: "current", clock: "fast" },
      { rule: "legacy", clock: "honest" },
    ],
    steps: 60,
    dropRequestRate: 0,
    dropResponseRate: 0,
    offlineRate: 0,
  });
  await fleet.chaos();
  for (const device of fleet.devices) device.createWorkout();
  await fleet.quiesce();
  return { t, fleet, backup: await exportTables(t) };
}

const seen = (device: SimDevice) => Object.fromEntries([...device.visible()].sort());
const onServer = async (fleet: Fleet) => Object.fromEntries([...visibleState(await fleet.server.records())].sort());
// What a person sees, whatever the ids are.
const values = (state: Record<string, string>) => Object.values(state).map((entry) => entry.split("|")[0]).sort();

async function expectPhonesMatchServer(fleet: Fleet) {
  expect(await fleet.quiesce()).toBe(true);
  const server = await onServer(fleet);
  for (const device of fleet.devices) expect(seen(device), device.name).toEqual(server);
  return server;
}

describe.each([1, 2, 3, 4, 5, 6, 7, 8])("phones after a restore, seed %i", (seed) => {
  test("vanished rows come back without changing what any phone shows", async () => {
    const { t, fleet, backup } = await phonesWithBackup(seed);
    // Life goes on after the backup.
    const [phone] = fleet.devices;
    const workout = [...phone.records.values()].find((r) => r.kind === "workoutSessions" && r.deletedAt === null)!;
    phone.createWorkout();
    phone.editValue(workout, "edited since");
    await fleet.quiesce();
    const before = await onServer(fleet);

    const damaged = await exportTables(t);
    const lost = new Set(backup.loggedSets.map((row) => row.clientId));
    damaged.loggedSets = damaged.loggedSets.filter((row) => !lost.has(row.clientId));
    damaged.workoutSessions = damaged.workoutSessions.filter((row) => row.clientId !== workout.id);
    await importTables(t, damaged);
    await fleet.quiesce();

    fleet.server.setServerTime();
    const plan = restore(backup, await exportTables(t));
    expect(plan.found.loggedSets.vanished).toBe(backup.loggedSets.length);
    await importTables(t, plan.tables);
    expect(await fleet.quiesce()).toBe(true);
    for (const device of fleet.devices) expect(seen(device), device.name).toEqual(before);
    // The server has every record again. The edited workout is the backup's older version there,
    // until the next edit on a phone brings the two together.
    expect(Object.keys(await onServer(fleet))).toEqual(Object.keys(before));
    phone.editValue(workout, "edited after the restore");
    expect((await expectPhonesMatchServer(fleet))[`workoutSessions:${workout.id}`]).toMatch(/^edited after the restore\|/);
  });

  test("damaged values are rolled back on every phone, and a phone's unsent edit still counts", async () => {
    const { t, fleet, backup } = await phonesWithBackup(seed);
    const before = await onServer(fleet);
    const damaged = await exportTables(t);
    let version = Math.max(...Object.values(damaged).flat().map((row) => row.serverUpdatedAt ?? 0));
    for (const row of [...damaged.loggedSets, ...damaged.loggedExercises]) {
      if (row.deletedAt !== null) continue;
      Object.assign(row, { notes: "damaged", updatedAt: row.updatedAt + 1, syncOrder: row.updatedAt + 1, serverUpdatedAt: ++version });
    }
    await importTables(t, damaged);
    await fleet.quiesce();
    expect(values(seen(fleet.devices[0]))).toContain("damaged");

    const [phone] = fleet.devices;
    const workout = [...phone.records.values()].find((r) => r.kind === "workoutSessions" && r.deletedAt === null)!;
    phone.network.online = false;
    phone.editValue(workout, "edited offline");
    fleet.server.setServerTime();
    const plan = restore(backup, await exportTables(t), { undoChanges: true });
    await importTables(t, plan.tables);
    const after = await expectPhonesMatchServer(fleet);
    const key = `workoutSessions:${workout.id}`;
    expect(after[key]).toMatch(/^edited offline\|/);
    delete after[key];
    delete before[key];
    expect(after).toEqual(before);
  });

  test("deleted workouts and exercises come back once, and phones don't delete them again", async () => {
    const { t, fleet, backup } = await phonesWithBackup(seed);
    // What was added and edited since the backup is deleted with the rest, and comes back too.
    const [phone] = fleet.devices;
    const records = (kind: string) => [...phone.records.values()].filter((r) => r.kind === kind && r.deletedAt === null);
    phone.editValue(records("workoutSessions")[0], "edited since");
    phone.addSet(records("loggedExercises")[0]);
    phone.createWorkout();
    await fleet.quiesce();
    const before = await onServer(fleet);
    expect(Object.keys(before).length).toBeGreaterThan(0);
    fleet.time += 60;
    const live = await exportTables(t);
    for (const kind of ["workoutSessions", "exercises"] as const) {
      for (const row of live[kind]) {
        if (row.deletedAt === null) await fleet.server.tombstone(kind, row.clientId, fleet.time);
      }
    }
    await fleet.quiesce();
    expect(seen(fleet.devices[0])).toEqual({});

    fleet.server.setServerTime();
    const plan = restore(backup, await exportTables(t), { undoDeletions: true });
    await importTables(t, plan.tables);
    const after = await expectPhonesMatchServer(fleet);
    expect(values(after)).toEqual(values(before));
    // History still points at a library exercise that exists.
    for (const entry of Object.values(after)) {
      const exercise = /exercise=([^|]*)/.exec(entry)![1];
      const old = before[`exercises:${exercise}`];
      expect(old, `${entry} points at a deleted exercise`).toBeUndefined();
    }
  });
});

const time = Date.UTC(2026, 5, 1) / 1000;
const row = (clientId: string, fields: Row = {}): Row => ({
  _id: `id-${clientId}`,
  _creationTime: 1,
  ownerTokenIdentifier,
  clientId,
  createdAt: time,
  updatedAt: time,
  deletedAt: null,
  serverUpdatedAt: time * 1000,
  ...fields,
});
const tablesWith = (rows: Tables): Tables => ({
  ...Object.fromEntries(tableNames.map((table) => [table, []])),
  ...rows,
});

describe("undoing a deletion", () => {
  const gone = { deletedAt: time + 60, updatedAt: time + 60 };
  const backup = tablesWith({
    workoutSessions: [row("w", { title: "before" })],
    loggedExercises: [row("e", { sessionClientId: "w", exerciseClientId: null })],
  });
  const liveRows = (tables: Tables, table: string) => tables[table].filter((r) => r.deletedAt === null);

  test("brings back what was added and edited since the backup", () => {
    const current = tablesWith({
      workoutSessions: [row("w", { title: "since", ...gone })],
      loggedExercises: [
        row("e", { sessionClientId: "w", exerciseClientId: null, ...gone }),
        row("e2", { sessionClientId: "w", exerciseClientId: null, ...gone }),
      ],
      // One deleted with the workout, and one the damage left live under it.
      loggedSets: [row("s", { loggedExerciseClientId: "e", ...gone }), row("s2", { loggedExerciseClientId: "e2" })],
    });
    const { tables, found } = restore(backup, current, { undoDeletions: true });
    const [workout, ...otherWorkouts] = liveRows(tables, "workoutSessions");
    expect(otherWorkouts).toEqual([]);
    expect(workout.title).toBe("since");
    const exercises = liveRows(tables, "loggedExercises");
    expect(exercises.map((r) => r.sessionClientId)).toEqual([workout.clientId, workout.clientId]);
    expect(liveRows(tables, "loggedSets").map((r) => r.loggedExerciseClientId).sort()).toEqual(exercises.map((r) => r.clientId).sort());
    expect(found.workoutSessions).toEqual({ vanished: 0, changed: 1, deleted: 1 });

    const rolledBack = restore(backup, current, { undoDeletions: true, undoChanges: true }).tables;
    expect(liveRows(rolledBack, "workoutSessions").map((r) => r.title)).toEqual(["before"]);
  });

  test("moves a set whose logged exercise vanished under the deleted workout", () => {
    const current = tablesWith({
      workoutSessions: [row("w", gone)],
      loggedSets: [row("s", { loggedExerciseClientId: "e" })],
    });
    const { tables } = restore(backup, current, { undoDeletions: true });
    const [exercise] = liveRows(tables, "loggedExercises");
    expect(liveRows(tables, "loggedSets").map((r) => r.loggedExerciseClientId)).toEqual([exercise.clientId]);
  });

  test("uses the backup when a phone deleted what had already vanished, which leaves only a placeholder", () => {
    const placeholder = { createdAt: 0, title: "", ...gone };
    const full = tablesWith({ ...backup, loggedSets: [row("s", { loggedExerciseClientId: "e", weight: 100 })] });
    const current = tablesWith({
      workoutSessions: [row("w", placeholder)],
      loggedExercises: [row("e", { sessionClientId: "", exerciseClientId: null, ...placeholder })],
      loggedSets: [row("s", { loggedExerciseClientId: "", weight: null, ...placeholder })],
    });
    const { tables, found } = restore(full, current, { undoDeletions: true });
    const [workout] = liveRows(tables, "workoutSessions");
    const [exercise] = liveRows(tables, "loggedExercises");
    expect(workout).toMatchObject({ title: "before", createdAt: time });
    expect(exercise.sessionClientId).toBe(workout.clientId);
    expect(liveRows(tables, "loggedSets")).toMatchObject([{ loggedExerciseClientId: exercise.clientId, weight: 100 }]);
    expect(found.loggedSets).toEqual({ vanished: 0, changed: 0, deleted: 1 });
  });

  test("leaves out what has no content or no workout to belong to", () => {
    const deletedBefore = tablesWith({ workoutSessions: [row("w", gone)] });
    const current = tablesWith({
      workoutSessions: [row("w", gone), row("placeholder", { createdAt: 0, ...gone })],
      loggedExercises: [
        row("under-deleted", { sessionClientId: "w", exerciseClientId: null, ...gone }),
        row("under-placeholder", { sessionClientId: "placeholder", exerciseClientId: null, ...gone }),
      ],
    });
    expect(restore(deletedBefore, current, { undoDeletions: true }).tables).toEqual(current);
  });
});

test("history keeps its name but not its link when a library exercise added since the backup vanished", () => {
  const gone = { deletedAt: time + 60, updatedAt: time + 60 };
  const logged = (clientId: string, sessionClientId: string, exerciseClientId: string, fields: Row = {}) =>
    row(clientId, { sessionClientId, exerciseClientId, exerciseSnapshotName: "Row", ...fields });
  const current = tablesWith({
    exercises: [row("deleted", gone)],
    workoutSessions: [row("w"), row("w2", gone)],
    loggedExercises: [
      logged("live", "w", "lost"),
      // A deleted library exercise is still a valid link.
      logged("kept", "w", "deleted"),
      logged("e2", "w2", "lost", gone),
    ],
  });
  const backup = tablesWith({ exercises: [row("deleted", gone)], workoutSessions: [row("w"), row("w2")] });
  const { tables, clearedExerciseLinks } = restore(backup, current, { undoDeletions: true });
  const [live, kept, tombstone, copy] = tables.loggedExercises;
  expect(live).toEqual({ ...current.loggedExercises[0], exerciseClientId: null });
  expect([kept, tombstone]).toEqual(current.loggedExercises.slice(1));
  expect(copy).toMatchObject({ exerciseClientId: null, exerciseSnapshotName: "Row", deletedAt: null });
  expect(clearedExerciseLinks).toBe(2);
});

// Every mix of damage, on rows from before and after the backup, against what must always hold.
test("any mix of damage leaves no recoverable row behind and no broken link", () => {
  for (let seed = 1; seed <= 3000; seed += 1) {
    let state = seed;
    const chance = (odds: number) => (state = (state * 48271) % 2147483647) / 2147483647 < odds;
    const gone = { deletedAt: time + 60, updatedAt: time + 60 };
    const added = { workoutSessions: ["w0", "w1", "w2"], exercises: ["x0", "x1", "x2"] };
    const after = tablesWith({
      ...Object.fromEntries(Object.entries(added).map(([table, names]) => [table, names.map((id) => row(id, { title: id }))])),
      loggedExercises: [0, 1, 2, 3, 4, 5].map((i) => row(`e${i}`, { title: `e${i}`, sessionClientId: `w${i % 3}`, exerciseClientId: `x${(i + seed) % 3}` })),
      loggedSets: [...Array(12).keys()].map((i) => row(`s${i}`, { title: `s${i}`, loggedExerciseClientId: `e${i % 6}` })),
    });
    const parentIn = (tables: Tables, table: string, r: Row) =>
      table === "loggedExercises" ? tables.workoutSessions.find((p) => p.clientId === r.sessionClientId)
      : table === "loggedSets" ? tables.loggedExercises.find((p) => p.clientId === r.loggedExerciseClientId)
      : { deletedAt: null };
    const order = ["exercises", "workoutSessions", "loggedExercises", "loggedSets"];
    // The backup holds some of the rows, never a child without its parent.
    const backup = tablesWith({});
    for (const table of order) {
      backup[table] = after[table].filter((r) => parentIn(backup, table, r) && chance(0.7)
        && (table !== "loggedExercises" || backup.exercises.some((x) => x.clientId === r.exerciseClientId)));
    }
    const damaged = tablesWith({});
    for (const table of order) {
      damaged[table] = after[table].filter(() => !chance(0.2)).map((r) => {
        if (chance(0.15)) return { ...r, ...gone, createdAt: 0, title: "", ...(r.sessionClientId ? { sessionClientId: "" } : {}), ...(r.loggedExerciseClientId ? { loggedExerciseClientId: "" } : {}) };
        return chance(0.3) ? { ...r, ...gone } : r;
      });
    }
    const undoChanges = chance(0.5);
    const { tables } = restore(backup, damaged, { undoDeletions: true, undoChanges });
    const ids = order.flatMap((table) => tables[table]).map((r) => r.clientId);
    expect(new Set(ids).size, `seed ${seed}: ids repeat`).toBe(ids.length);
    const recoverable = tablesWith({});
    const shown = tablesWith({});
    for (const table of order) {
      const live = tables[table].filter((r) => r.deletedAt === null);
      const content = [...damaged[table].filter((r) => r.createdAt !== 0), ...backup[table]];
      recoverable[table] = after[table].filter((r) =>
        content.some((c) => c.clientId === r.clientId) && parentIn(recoverable, table, r));
      // What the apps show: live, under a live workout.
      shown[table] = live.filter((r) => parentIn(shown, table, r)?.deletedAt === null);
      const titles = (rows: Row[]) => rows.map((r) => r.title).sort();
      expect(titles(shown[table]), `seed ${seed}: ${table}`).toEqual(titles(recoverable[table]));
      for (const r of live) {
        if (!r.exerciseClientId) continue;
        expect(tables.exercises.some((x) => x.clientId === r.exerciseClientId), `seed ${seed}: ${r.title}`).toBe(true);
      }
    }
  }
});

describe("what a restore leaves alone", () => {
  test("an unchanged backup changes nothing", () => {
    const tables = tablesWith({ workoutSessions: [row("w")], userSettings: [row("s")] });
    expect(restore(tables, tables, { undoChanges: true, undoDeletions: true }).tables).toEqual(tables);
  });

  test("changes and deletions are only counted until they are asked for", () => {
    const backup = tablesWith({ workoutSessions: [row("a", { title: "old" }), row("b")] });
    const current = tablesWith({ workoutSessions: [row("a", { title: "new" }), row("b", { deletedAt: time })] });
    const plan = restore(backup, current);
    expect(plan.tables).toEqual(current);
    expect(plan.found.workoutSessions).toEqual({ vanished: 0, changed: 1, deleted: 1 });
  });

  test("a deleted account stays deleted, but a deletion that only started doesn't block it", () => {
    const backup = tablesWith({ workoutSessions: [row("w")], accountDeletionMarkers: [{ _id: "old", ownerTokenIdentifier, phaseRaw: "deleting" }] });
    const withMarker = (phaseRaw?: string) =>
      tablesWith({ accountDeletionMarkers: [{ _id: "m", ownerTokenIdentifier, phaseRaw }] });
    for (const phase of ["deleting", "deletionIncomplete", "cloudDataDeleted", undefined]) {
      expect(restore(backup, withMarker(phase)).tables).toEqual(withMarker(phase));
    }
    expect(restore(backup, withMarker("started")).tables.workoutSessions).toHaveLength(1);
    // A lost marker can't be told from damage, so the account is reported for a check in Clerk.
    const plan = restore(backup, tablesWith({}));
    expect(plan.ownersWithNothingLeft).toEqual([ownerTokenIdentifier]);
    expect(plan.tables.accountDeletionMarkers).toEqual([]);
    expect(restore(backup, tablesWith({}), { skipOwners: [ownerTokenIdentifier] }).tables.workoutSessions).toEqual([]);
  });

  test("settings a phone has made again are not doubled", () => {
    const backup = tablesWith({ userSettings: [row("old")] });
    const current = tablesWith({ userSettings: [row("new")] });
    expect(restore(backup, current, { undoDeletions: true }).tables).toEqual(current);
  });

  test("a vanished set stays deleted when its workout was deleted since", () => {
    const backup = tablesWith({
      workoutSessions: [row("w")],
      loggedExercises: [row("e", { sessionClientId: "w", exerciseClientId: null })],
      loggedSets: [row("s", { loggedExerciseClientId: "e" })],
    });
    const current = tablesWith({ workoutSessions: [row("w", { deletedAt: time + 5, updatedAt: time + 5 })] });
    const { tables } = restore(backup, current);
    expect(tables.loggedExercises[0].deletedAt).toBe(time + 5);
    expect(tables.loggedSets[0].deletedAt).toBe(time + 5);
  });

  test("whole numbers keep the decimal point Convex needs to read them as floats", () => {
    expect(documentLine({ rest: 90, at: 1798000000000, weight: 100.5, done: true, entries: [{ order: 0 }], gone: null }))
      .toBe('{"rest":90.0,"at":1798000000000.0,"weight":100.5,"done":true,"entries":[{"order":0.0}],"gone":null}\n');
  });
});
