// uploadBatch must do exactly what the same uploads would do one mutation at a
// time, so most tests here run both ways and compare replies and stored rows.

import { convexTest } from "convex-test";
import { type FunctionArgs } from "convex/server";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import schema from "./schema";
import { Rng } from "./syncSim/rng.sim";

declare global {
  interface ImportMeta {
    glob(pattern: string): Record<string, () => Promise<any>>;
  }
}

const modules = import.meta.glob("./**/*.{ts,js}");

type Entry = FunctionArgs<typeof api.sync.uploadBatch>["entries"][number];
type Result = { status: string; code?: string; message?: string };
type TestDb = ReturnType<typeof convexTest<typeof schema.tables>>;

const issuer = "https://glad-krill-22.clerk.accounts.dev";
const owner = { subject: "user_a", issuer, tokenIdentifier: `${issuer}|user_a` };
const otherOwner = { subject: "user_b", issuer, tokenIdentifier: `${issuer}|user_b` };

const tables = [
  "userSettings",
  "exercises",
  "workoutSessions",
  "loggedExercises",
  "loggedSets",
  "workoutTemplates",
] as const;

// Server time for every test: 2026-03-01T00:00:00Z, in seconds.
const now = Date.UTC(2026, 2, 1) / 1000;

beforeEach(() => {
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.setSystemTime(now * 1000);
});

afterEach(() => {
  vi.useRealTimers();
});

// convex-test reads a frozen clock 1 ms later after the first commit. Commit
// twice so every upload in both databases sees the same time.
async function testDb(): Promise<TestDb> {
  const t = convexTest(schema, modules);
  await t.run(async () => {});
  await t.run(async () => {});
  return t;
}

function syncFields(clientId: string, overrides: Record<string, unknown>) {
  return { clientId, createdAt: now - 600, updatedAt: now - 60, deletedAt: null, ...overrides };
}

function session(clientId: string, overrides: Record<string, unknown> = {}): Entry {
  return {
    kind: "workoutSessions",
    record: {
      title: "Push Day",
      startedAt: now - 3600,
      endedAt: now - 1800,
      durationSeconds: 1800,
      notes: "",
      referenceNotes: null,
      statusRaw: "completed",
      sourceRaw: "blank",
      sourceSessionID: null,
      healthLinkID: null,
      ...syncFields(clientId, overrides),
    },
  };
}

function loggedExercise(clientId: string, sessionClientId: string, overrides: Record<string, unknown> = {}): Entry {
  return {
    kind: "loggedExercises",
    record: {
      sessionClientId,
      exerciseClientId: null,
      orderIndex: 0,
      exerciseSnapshotName: "Bench Press",
      notes: "",
      referenceNotes: null,
      ...syncFields(clientId, overrides),
    },
  };
}

function loggedSet(clientId: string, loggedExerciseClientId: string, overrides: Record<string, unknown> = {}): Entry {
  return {
    kind: "loggedSets",
    record: {
      loggedExerciseClientId,
      orderIndex: 0,
      weight: 135,
      reps: 10,
      rpe: null,
      kindRaw: "working",
      isCompleted: true,
      completedAt: now - 3000,
      notes: "",
      healthLinkID: null,
      ...syncFields(clientId, overrides),
    },
  };
}

function exercise(clientId: string, overrides: Record<string, unknown> = {}): Entry {
  return {
    kind: "exercises",
    record: {
      seedIdentifier: null,
      name: "Bench Press",
      categoryRaw: "strength",
      equipmentRaw: "barbell",
      primaryMuscleRaw: "Chest",
      notes: "",
      isArchived: false,
      isSeeded: false,
      ...syncFields(clientId, overrides),
    },
  };
}

function template(clientId: string, overrides: Record<string, unknown> = {}): Entry {
  const entry = {
    id: "entry",
    exerciseClientId: null,
    exerciseSnapshotName: "Bench Press",
    exerciseSnapshotEquipmentRaw: "barbell",
    exerciseSnapshotPrimaryMuscleGroupRaw: "chest",
    supersetGroupID: null,
  };
  return { kind: "workoutTemplates", record: { name: "Push", entries: [entry], ...syncFields(clientId, overrides) } };
}

function userSettings(clientId: string, overrides: Record<string, unknown> = {}): Entry {
  return {
    kind: "userSettings",
    record: {
      weightUnitRaw: "pounds",
      defaultRestTimerSeconds: 120,
      hasCompletedOnboarding: true,
      ...syncFields(clientId, overrides),
    },
  };
}

function tombstone(entityKind: (typeof tables)[number], clientId: string, deletedAt = now - 30): Entry {
  return { kind: "tombstone", entityKind, clientId, deletedAt };
}

// The app's push order: a workout, its logged exercises, then their sets.
function workout(id: string, exerciseCount = 6, setsPerExercise = 4): Entry[] {
  const exerciseIds = Array.from({ length: exerciseCount }, (_, index) => `${id}-le${index}`);
  return [
    session(id),
    ...exerciseIds.map((exerciseId, orderIndex) => loggedExercise(exerciseId, id, { orderIndex })),
    ...exerciseIds.flatMap((exerciseId) =>
      Array.from({ length: setsPerExercise }, (_, orderIndex) =>
        loggedSet(`${exerciseId}-s${orderIndex}`, exerciseId, { orderIndex }),
      ),
    ),
  ];
}

function errorData(error: unknown): { code?: string; message?: string } {
  const data = (error as { data?: unknown }).data;
  return typeof data === "string" ? JSON.parse(data) : ((data ?? {}) as { code?: string });
}

function uploadOne(t: TestDb, entry: Entry): Promise<Result> {
  const client = t.withIdentity(owner);
  switch (entry.kind) {
    case "tombstone": {
      const { kind: _kind, ...args } = entry;
      return client.mutation(api.sync.tombstone, args);
    }
    case "userSettings":
      return client.mutation(api.sync.upsertUserSettings, { record: entry.record });
    case "exercises":
      return client.mutation(api.sync.upsertExercise, { record: entry.record });
    case "workoutSessions":
      return client.mutation(api.sync.upsertWorkoutSession, { record: entry.record });
    case "loggedExercises":
      return client.mutation(api.sync.upsertLoggedExercise, { record: entry.record });
    case "loggedSets":
      return client.mutation(api.sync.upsertLoggedSet, { record: entry.record });
    case "workoutTemplates":
      return client.mutation(api.sync.upsertWorkoutTemplate, { record: entry.record });
  }
}

async function uploadOneByOne(t: TestDb, entries: Entry[]): Promise<Result[]> {
  const results: Result[] = [];
  for (const entry of entries) {
    try {
      results.push(await uploadOne(t, entry));
    } catch (error) {
      const { code, message } = errorData(error);
      if (code === undefined) throw error;
      results.push({ status: "rejected", code, message });
    }
  }
  return results;
}

async function uploadBatch(t: TestDb, entries: Entry[]): Promise<Result[]> {
  return (await t.withIdentity(owner).mutation(api.sync.uploadBatch, { entries })).results;
}

// Sends the way the contract asks a client to: whatever got no result goes in the next call.
async function uploadInBatches(t: TestDb, entries: Entry[], nextSize: () => number): Promise<Result[]> {
  const results: Result[] = [];
  while (results.length < entries.length) {
    const reply = await uploadBatch(t, entries.slice(results.length, results.length + nextSize()));
    expect(reply.length).toBeGreaterThan(0);
    results.push(...reply);
  }
  return results;
}

// Every stored field of every synced row, without the ids the database invents.
async function storedRows(t: TestDb) {
  return await t.run(async (ctx) => {
    const rows: Record<string, unknown[]> = {};
    for (const table of tables) {
      rows[table] = (await ctx.db.query(table).withIndex("by_ownerTokenIdentifier_and_serverUpdatedAt").collect()).map(
        ({ _id, _creationTime, ...row }) => row,
      );
    }
    return rows;
  });
}

type Row = { table: (typeof tables)[number]; fields: Record<string, unknown> };

function storedRow(entry: Entry, stored: Record<string, unknown>): Row {
  if (entry.kind === "tombstone") throw new Error("A tombstone is not a row");
  const { clientId } = entry.record;
  return { table: entry.kind, fields: { ...entry.record, ...stored, clientId, ownerTokenIdentifier: owner.tokenIdentifier } };
}

async function insertRows(t: TestDb, rows: Row[]): Promise<void> {
  await t.run(async (ctx) => {
    for (const { table, fields } of rows) await ctx.db.insert(table as "exercises", fields as any);
  });
}

async function expectSameAsOneByOne(entries: Entry[], nextSize: () => number, seed?: (t: TestDb) => Promise<void>) {
  const single = await testDb();
  const batched = await testDb();
  await seed?.(single);
  await seed?.(batched);
  const expected = await uploadOneByOne(single, entries);
  expect(await uploadInBatches(batched, entries, nextSize)).toEqual(expected);
  expect(await storedRows(batched)).toEqual(await storedRows(single));
  return expected;
}

// A few ids per table, so uploads, deletes and missing parents keep colliding.
function randomEntry(rng: Rng): Entry {
  const id = (kind: string) => `${kind}-${rng.int(4)}`;
  const stamp = () => now + rng.pick([-5000, -3000, -2999.9995, -100, -1, 0, 0.5, 900]) + rng.pick([0, 0, 0.001, 0.25]);
  const kind = rng.weighted({
    userSettings: 1,
    exercises: 1,
    workoutSessions: 1,
    loggedExercises: 2,
    loggedSets: 2,
    workoutTemplates: 1,
    tombstone: 1,
  });
  if (kind === "tombstone") {
    const entityKind = rng.pick(tables);
    return tombstone(entityKind, id(entityKind), rng.chance(0.02) ? Infinity : stamp());
  }
  const text = rng.pick(["", "a", "b"]);
  const common = {
    updatedAt: stamp(),
    deletedAt: rng.chance(0.12) ? stamp() : null,
    ...rng.pick([{}, { baseUpdatedAt: null }, { baseUpdatedAt: stamp() }]),
  };
  switch (kind) {
    case "userSettings":
      return userSettings(id(kind), { ...common, weightUnitRaw: rng.pick(["pounds", "kilograms"]) });
    case "exercises":
      return exercise(id(kind), { ...common, name: text, ...(rng.chance(0.5) ? { primaryMuscleGroupRaw: "chest" } : {}) });
    case "workoutSessions":
      return session(id(kind), {
        ...common,
        notes: text,
        durationSeconds: rng.chance(0.03) ? NaN : 60,
        ...(rng.chance(0.5) ? { sourceTemplateID: null } : {}),
      });
    case "loggedExercises":
      return loggedExercise(id(kind), id("workoutSessions"), {
        ...common,
        exerciseClientId: rng.chance(0.5) ? null : id("exercises"),
        orderIndex: rng.int(3),
        notes: text,
        ...(rng.chance(0.5) ? { supersetGroupID: rng.pick([null, "group"]) } : {}),
        ...rng.pick([
          {},
          { fieldScope: "layout" },
          { fieldScope: "content" },
          { fieldScope: "layout", otherScopeUpdatedAt: stamp() },
          { fieldScope: "content", otherScopeUpdatedAt: stamp() },
          { fieldScope: "layout", pendingCreateUpdatedAt: stamp() },
        ]),
      });
    case "loggedSets":
      return loggedSet(id(kind), id("loggedExercises"), { ...common, reps: rng.int(3), notes: text });
    case "workoutTemplates":
      return template(id(kind), { ...common, name: text });
  }
}

describe("uploadBatch matches one mutation per entry", () => {
  test.each(Array.from({ length: 30 }, (_, index) => index + 1))("random history, seed %i", async (seed) => {
    const rng = new Rng(seed);
    const entries = Array.from({ length: 120 }, () => randomEntry(rng));
    const results = await expectSameAsOneByOne(entries, () => 1 + rng.int(60));
    // Equality proves little unless the history reaches the interesting outcomes.
    expect(results.map((result) => result.code ?? result.status)).toEqual(
      expect.arrayContaining(["inserted", "updated", "ignored_stale", "tombstoned", "missingParent"]),
    );
  });

  test("every shared merge vector", async () => {
    const { readFileSync } = (await import(/* @vite-ignore */ "node:fs" as string)) as {
      readFileSync(path: URL, encoding: "utf8"): string;
    };
    // The format is described in syncMergeVectors.test.ts.
    const vectors = JSON.parse(readFileSync(new URL("./syncSim/merge-vectors.json", import.meta.url), "utf8"));
    vi.setSystemTime(vectors.nowSeconds * 1000);

    const cases: { stored: Row | null; entry: Entry }[] = [];
    // The change feed needs its own version per row, so spread the vectors' shared one.
    const row = (entry: Entry, stored: Record<string, any> | null): Row | null =>
      stored === null
        ? null
        : storedRow(entry, { ...stored, serverUpdatedAt: stored.serverUpdatedAt + cases.length / 10_000 });
    const live = { createdAt: 1, updatedAt: 1, deletedAt: null, serverUpdatedAt: 1 };
    const parents = [
      row(session("live"), live),
      row(session("deleted"), { ...live, updatedAt: 995, deletedAt: 995, serverUpdatedAt: 2 }),
    ];

    vectors.upsert.forEach(([name, updatedAt, deletedAt, base, sameContent, parentDeletedAt]: any[], index: number) => {
      const parent = parentDeletedAt === null ? "live" : "deleted";
      const content = { orderIndex: 0, notes: "stored" };
      cases.push({
        stored: row(loggedExercise(`upsert-${index}`, parent, content), vectors.storedCases[name]),
        entry: loggedExercise(`upsert-${index}`, parent, {
          ...content,
          createdAt: 900,
          updatedAt,
          deletedAt,
          ...(sameContent ? {} : { notes: "new" }),
          ...(base === "absent" ? {} : { baseUpdatedAt: base }),
        }),
      });
    });
    vectors.merge.forEach(([layoutSyncOrder, versions, deletedAt, incoming]: any[], index: number) => {
      const { clientId: _clientId, ...stored } = vectors.mergeStored;
      const { orderIndex, supersetGroupID, notes } = stored;
      const content = { orderIndex, supersetGroupID, notes, createdAt: 900 };
      cases.push({
        stored: row(loggedExercise(`merge-${index}`, "live", content), {
          ...stored,
          deletedAt,
          ...(layoutSyncOrder === null ? {} : { layoutSyncOrder }),
          ...(versions === null ? {} : { publishedVersions: versions }),
        }),
        entry: loggedExercise(`merge-${index}`, "live", { ...content, ...incoming }),
      });
    });
    vectors.tombstone.forEach(([name, deletedAt]: any[], index: number) => {
      cases.push({
        stored: row(loggedSet(`tombstone-${index}`, "none"), vectors.storedCases[name]),
        entry: tombstone("loggedSets", `tombstone-${index}`, deletedAt),
      });
    });
    expect(cases.length).toBe(vectors.upsert.length + vectors.merge.length + vectors.tombstone.length);

    // convex-test scans whole tables, so a database per batch keeps this fast.
    for (let start = 0; start < cases.length; start += 250) {
      const batch = cases.slice(start, start + 250);
      const rows = [...parents, ...batch.map(({ stored }) => stored)].filter((stored) => stored !== null);
      await expectSameAsOneByOne(batch.map(({ entry }) => entry), () => 250, async (t) => {
        await insertRows(t, rows);
      });
    }
  }, 60_000);
});

describe("uploadBatch rejections", () => {
  test("a rejected entry writes nothing and the others still apply, in order", async () => {
    const t = await testDb();
    const results = await uploadBatch(t, [
      session("bad", { durationSeconds: NaN }),
      loggedExercise("orphan", "bad"),
      loggedSet("orphan-set", "orphan"),
      ...workout("good", 1, 1),
      loggedExercise("unknown-exercise", "good", { exerciseClientId: "never-uploaded" }),
      tombstone("exercises", "bad-delete", Infinity),
      exercise("last"),
    ]);

    expect(results.map((result) => result.code ?? result.status)).toEqual([
      "invalidPayload",
      "missingParent",
      "missingParent",
      "inserted",
      "inserted",
      "inserted",
      "missingExerciseReference",
      "invalidPayload",
      "inserted",
    ]);
    const rows = await storedRows(t);
    expect(tables.flatMap((table) => rows[table].map((row) => (row as { clientId: string }).clientId))).toEqual([
      "last",
      "good",
      "good-le0",
      "good-le0-s0",
    ]);
  });

  test("children of a rejected edit apply when the server already has the parent", async () => {
    const t = await testDb();
    await uploadBatch(t, [session("s")]);

    const results = await uploadBatch(t, [
      session("s", { updatedAt: now, notes: "edited", durationSeconds: NaN }),
      loggedExercise("le", "s"),
    ]);

    expect(results.map((result) => result.code ?? result.status)).toEqual(["invalidPayload", "inserted"]);
    expect((await storedRows(t)).workoutSessions).toMatchObject([{ notes: "", updatedAt: now - 60 }]);
  });

  test("an error without a code fails the call and applies nothing", async () => {
    const t = await testDb();
    // Two rows with one clientId, which the server never writes and cannot resolve.
    await uploadBatch(t, [exercise("twin")]);
    await t.run(async (ctx) => {
      const { _id, _creationTime, ...row } = (await ctx.db.query("exercises").first())!;
      await ctx.db.insert("exercises", { ...row, serverUpdatedAt: row.serverUpdatedAt + 1 });
    });
    const before = await storedRows(t);

    await expect(uploadBatch(t, [exercise("fine"), exercise("twin")])).rejects.toThrow("unique()");
    expect(await storedRows(t)).toEqual(before);
  });
});

describe("uploadBatch access control", () => {
  test("an unauthenticated call fails as a whole", async () => {
    const t = await testDb();
    const error = await t.mutation(api.sync.uploadBatch, { entries: [exercise("e")] }).catch((error) => error);
    expect(errorData(error).code).toBe("unauthenticated");
  });

  test.each([
    { phaseRaw: "started" as const, ageHours: 1, blocks: true },
    { phaseRaw: "started" as const, ageHours: 25, blocks: false },
    { phaseRaw: "deleting" as const, ageHours: 25, blocks: true },
  ])("a $phaseRaw account deletion from $ageHours h ago: blocks $blocks", async ({ phaseRaw, ageHours, blocks }) => {
    const t = await testDb();
    await t.run(async (ctx) => {
      await ctx.db.insert("accountDeletionMarkers", {
        ownerTokenIdentifier: owner.tokenIdentifier,
        cancellationToken: "device",
        createdAt: (now - ageHours * 3600) * 1000,
        phaseRaw,
      });
    });

    const outcome = await uploadBatch(t, [exercise("e")]).catch((error) => errorData(error).code);

    expect(outcome).toEqual(blocks ? "accountDeletionInProgress" : [expect.objectContaining({ status: "inserted" })]);
    expect((await storedRows(t)).exercises).toHaveLength(blocks ? 0 : 1);
  });

  test("a batch cannot touch or attach to another owner's records", async () => {
    const t = await testDb();
    await t.withIdentity(otherOwner).mutation(api.sync.uploadBatch, { entries: workout("w", 1, 1) });
    const theirs = await storedRows(t);

    const results = await uploadBatch(t, [loggedExercise("mine", "w"), tombstone("workoutSessions", "w")]);

    expect(results.map((result) => result.code ?? result.status)).toEqual(["missingParent", "tombstoned"]);
    const rows = await storedRows(t);
    for (const table of tables) {
      expect(rows[table]).toEqual(expect.arrayContaining(theirs[table]));
    }
  });
});

describe("uploadBatch with one record more than once", () => {
  test("the later edit wins and the earlier one cannot undo it", async () => {
    const older = exercise("e", { name: "Older", updatedAt: now - 20, baseUpdatedAt: null });
    const newer = exercise("e", { name: "Newer", updatedAt: now - 10, baseUpdatedAt: null });
    for (const [entries, statuses] of [
      [[older, newer], ["inserted", "updated"]],
      [[newer, older], ["inserted", "ignored_stale"]],
    ] as const) {
      const t = await testDb();
      expect((await uploadBatch(t, [...entries])).map((result) => result.status)).toEqual(statuses);
      expect((await storedRows(t)).exercises).toMatchObject([{ name: "Newer" }]);
    }
  });

  test("a delete wins on either side of the upload and keeps its fields", async () => {
    const upload = exercise("e", { name: "Kept", updatedAt: now - 10, baseUpdatedAt: null });
    const remove = tombstone("exercises", "e");
    for (const entries of [
      [upload, remove],
      [remove, upload],
    ]) {
      const t = await testDb();
      await uploadBatch(t, entries);
      expect((await storedRows(t)).exercises).toMatchObject([{ name: "Kept", deletedAt: now - 30 }]);
    }
  });
});

test("sending a batch again after a lost reply changes nothing", async () => {
  const t = await testDb();
  await uploadBatch(t, workout("old"));
  const entries = [
    ...workout("new"),
    // An edit and its own later edit, a delete that cascades, and an upload of a deleted record.
    loggedSet("new-le0-s0", "new-le0", { reps: 11, updatedAt: now - 50, baseUpdatedAt: now - 60 }),
    loggedSet("new-le0-s0", "new-le0", { reps: 12, updatedAt: now - 40, baseUpdatedAt: now - 60 }),
    tombstone("workoutSessions", "old"),
    loggedSet("old-le0-s0", "old-le0", { reps: 11, updatedAt: now - 50, baseUpdatedAt: now - 60 }),
    session("bad", { durationSeconds: NaN }),
  ];
  await uploadBatch(t, entries);
  // Another device edits one of the new sets before the retry arrives.
  await uploadOne(t, loggedSet("new-le1-s0", "new-le1", { reps: 5, updatedAt: now - 5, baseUpdatedAt: now - 60 }));
  const before = await storedRows(t);

  const retry = await uploadBatch(t, entries);

  expect(await storedRows(t)).toEqual(before);
  expect(new Set(retry.map((result) => result.code ?? result.status))).toEqual(
    new Set(["ignored_stale", "tombstoned", "invalidPayload"]),
  );
});

describe("uploadBatch stopping early", () => {
  const longNotes = "n".repeat(900_000);
  test.each([
    {
      name: "at 250 entries",
      seeded: [],
      entries: Array.from({ length: 260 }, (_, index) => exercise(`e${index}`)),
      firstCall: (count: number) => expect(count).toBe(250),
    },
    {
      name: "when deletes cascade over many rows",
      seeded: Array.from({ length: 6 }, (_, index) => workout(`w${index}`, 1, 300)).flat(),
      entries: Array.from({ length: 6 }, (_, index) => tombstone("workoutSessions", `w${index}`)),
      firstCall: (count: number) => {
        expect(count).toBeGreaterThan(1);
        expect(count).toBeLessThan(6);
      },
    },
    {
      name: "when records are very large",
      seeded: [],
      entries: Array.from({ length: 12 }, (_, index) => exercise(`e${index}`, { notes: longNotes })),
      firstCall: (count: number) => expect(count).toBe(10),
    },
  ])("$name, a shorter reply covers what was applied", async ({ seeded, entries, firstCall }) => {
    const single = await testDb();
    const batched = await testDb();
    const rows = seeded.map((entry, index) => storedRow(entry, { serverUpdatedAt: index + 1 }));
    for (const t of [single, batched]) await insertRows(t, rows);

    const first = await uploadBatch(batched, entries);
    firstCall(first.length);
    expect(first).toEqual(await uploadOneByOne(single, entries.slice(0, first.length)));
    expect(await storedRows(batched)).toEqual(await storedRows(single));

    const rest = entries.slice(first.length);
    expect(await uploadInBatches(batched, rest, () => rest.length)).toEqual(await uploadOneByOne(single, rest));
    expect(await storedRows(batched)).toEqual(await storedRows(single));
  }, 30_000);
});
