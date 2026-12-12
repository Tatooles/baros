import { convexTest } from "convex-test";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import schema from "./schema";
import { decideUpsert, effectiveStoredTime } from "./sync/merge";

declare global {
  interface ImportMeta {
    glob(pattern: string): Record<string, () => Promise<any>>;
  }
}

const modules = import.meta.glob("./**/*.{ts,js}");

const owner = {
  subject: "user_a",
  issuer: "https://glad-krill-22.clerk.accounts.dev",
  tokenIdentifier: "https://glad-krill-22.clerk.accounts.dev|user_a",
};

const zeroCursors = {
  userSettings: 0,
  exercises: 0,
  workoutSessions: 0,
  loggedExercises: 0,
  loggedSets: 0,
};

// Server time for every test: 2026-03-01T00:00:00Z, in seconds.
const now = Date.UTC(2026, 2, 1) / 1000;
const minute = 60;
const month = 30 * 24 * 60 * 60;

function exercise(updatedAt: number, overrides: Record<string, unknown> = {}) {
  return {
    clientId: "exercise-1",
    seedIdentifier: null,
    name: "Bench Press",
    categoryRaw: "strength",
    equipmentRaw: "barbell",
    primaryMuscleRaw: "Chest",
    primaryMuscleGroupRaw: "chest",
    notes: "",
    isArchived: false,
    isSeeded: false,
    createdAt: now - 3600,
    updatedAt,
    deletedAt: null,
    ...overrides,
  };
}

function session(updatedAt: number, overrides: Record<string, unknown> = {}) {
  return {
    clientId: "session-1",
    title: "Push Day",
    startedAt: now - 3600,
    endedAt: now - 1800,
    durationSeconds: 1800,
    notes: "",
    referenceNotes: null,
    statusRaw: "completed" as const,
    sourceRaw: "blank" as const,
    sourceSessionID: null,
    healthLinkID: null,
    createdAt: now - 3600,
    updatedAt,
    deletedAt: null,
    ...overrides,
  };
}

function loggedExercise(updatedAt: number, overrides: Record<string, unknown> = {}) {
  return {
    clientId: "logged-exercise-1",
    sessionClientId: "session-1",
    exerciseClientId: "exercise-1",
    orderIndex: 0,
    exerciseSnapshotName: "Bench Press",
    exerciseSnapshotEquipmentRaw: "barbell",
    exerciseSnapshotPrimaryMuscleGroupRaw: "chest",
    hasSnapshotMetadata: true,
    notes: "",
    referenceNotes: null,
    sourceLoggedExerciseID: null,
    createdAt: now - 3600,
    updatedAt,
    deletedAt: null,
    ...overrides,
  };
}

function set(updatedAt: number, overrides: Record<string, unknown> = {}) {
  return {
    clientId: "logged-set-1",
    loggedExerciseClientId: "logged-exercise-1",
    orderIndex: 0,
    weight: 135,
    reps: 10,
    rpe: null,
    kindRaw: "working" as const,
    isCompleted: true,
    completedAt: now - 3000,
    notes: "",
    healthLinkID: null,
    sourceLoggedSetID: null,
    createdAt: now - 3600,
    updatedAt,
    deletedAt: null,
    ...overrides,
  };
}

beforeEach(() => {
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.setSystemTime(now * 1000);
});

afterEach(() => {
  vi.useRealTimers();
});

async function seedWorkout(client: ReturnType<ReturnType<typeof convexTest>["withIdentity"]>) {
  const createdAt = now - 600;
  await client.mutation(api.sync.upsertExercise, { record: exercise(createdAt) });
  await client.mutation(api.sync.upsertWorkoutSession, { record: session(createdAt) });
  await client.mutation(api.sync.upsertLoggedExercise, { record: loggedExercise(createdAt) });
  await client.mutation(api.sync.upsertLoggedSet, { record: set(createdAt) });
}

// Installed builds adopt a pulled record only when its updatedAt is greater
// than their own copy's (SyncConflictResolver).
function legacyClientAdopts(local: { updatedAt: number }, pulled: { updatedAt: number }): boolean {
  return pulled.updatedAt > local.updatedAt;
}

describe("#97 delete versus edit", () => {
  test("a newer edit from another device cannot revive a deleted workout", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    await seedWorkout(client);

    // Device A deletes the workout; device B, offline, edits it later.
    await client.mutation(api.sync.tombstone, {
      entityKind: "workoutSessions",
      clientId: "session-1",
      deletedAt: now - 300,
    });
    const deviceBEdit = session(now - 60, { title: "Edited offline" });
    const result = await client.mutation(api.sync.upsertWorkoutSession, { record: deviceBEdit });

    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    const stored = changes.workoutSessions[0];
    expect(result.status).toBe("ignored_stale");
    expect(stored.deletedAt).toBe(now - 300);
    // Device B's edit is kept on the tombstone, so it stays recoverable.
    expect(stored.title).toBe("Edited offline");
    // And device B, running an installed build, adopts the delete.
    expect(legacyClientAdopts(deviceBEdit, stored)).toBe(true);
  });

  test("deleting a workout deletes its logged exercises and sets on the server", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    await seedWorkout(client);

    await client.mutation(api.sync.tombstone, {
      entityKind: "workoutSessions",
      clientId: "session-1",
      deletedAt: now - 300,
    });

    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    expect(changes.loggedExercises[0].deletedAt).toBe(now - 300);
    expect(changes.loggedSets[0].deletedAt).toBe(now - 300);
    expect(changes.loggedSets[0].updatedAt).toBeGreaterThan(now - 600);
    // The exercise library is not part of the workout.
    expect(changes.exercises[0].deletedAt).toBeNull();
  });

  test("a set added offline to a deleted workout is kept as deleted instead of rejected forever", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    await seedWorkout(client);
    await client.mutation(api.sync.tombstone, {
      entityKind: "workoutSessions",
      clientId: "session-1",
      deletedAt: now - 300,
    });

    // Older servers threw here, which blocked the device's whole queue (#96).
    const result = await client.mutation(api.sync.upsertLoggedSet, {
      record: set(now - 60, { clientId: "logged-set-2", weight: 155 }),
    });

    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    const added = changes.loggedSets.find((row) => row.clientId === "logged-set-2");
    expect(result.status).toBe("ignored_stale");
    expect(added).toMatchObject({ deletedAt: now - 300, weight: 155 });
    expect(added!.updatedAt).toBeGreaterThan(now - 60);
  });

  test("a set added to a live workout still needs its logged exercise to exist", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    await seedWorkout(client);

    await expect(
      client.mutation(api.sync.upsertLoggedSet, {
        record: set(now - 60, { clientId: "logged-set-2", loggedExerciseClientId: "missing" }),
      }),
    ).rejects.toThrow("Cannot upsert active logged set without its logged exercise parent.");
  });

  test("deleting a workout again deletes children an older server left live", async () => {
    const t = convexTest(schema, modules);
    const client = t.withIdentity(owner);
    await seedWorkout(client);
    // Old server: the workout tombstone did not cascade.
    await t.run(async (ctx) => {
      const sessionRow = await ctx.db.query("workoutSessions").unique();
      await ctx.db.patch(sessionRow!._id, { deletedAt: now - 300, updatedAt: now - 300 });
    });

    const result = await client.mutation(api.sync.tombstone, {
      entityKind: "workoutSessions",
      clientId: "session-1",
      deletedAt: now - 200,
    });

    const children = await t.run(async (ctx) => ({
      loggedExercise: await ctx.db.query("loggedExercises").unique(),
      set: await ctx.db.query("loggedSets").unique(),
    }));
    expect(result.status).toBe("tombstoned");
    expect(children.loggedExercise!.deletedAt).toBe(now - 300);
    expect(children.set!.deletedAt).toBe(now - 300);
  });

  test("any upload of a deleted workout also deletes children an older server left live", async () => {
    for (const path of ["insert", "already deleted", "older upload"] as const) {
      const t = convexTest(schema, modules);
      const client = t.withIdentity(owner);
      await seedWorkout(client);
      await t.run(async (ctx) => {
        const sessionRow = await ctx.db.query("workoutSessions").unique();
        if (path === "insert") {
          // A partial wipe removed the workout row but left its children.
          await ctx.db.delete(sessionRow!._id);
        } else {
          // Old server: the workout tombstone did not cascade.
          await ctx.db.patch(sessionRow!._id, { deletedAt: now - 300, updatedAt: now - 300 });
        }
      });

      await client.mutation(api.sync.upsertWorkoutSession, {
        record: path === "older upload" ? session(now - 400) : session(now - 200, { deletedAt: now - 200 }),
      });

      const children = await t.run(async (ctx) => ({
        loggedExercise: await ctx.db.query("loggedExercises").unique(),
        set: await ctx.db.query("loggedSets").unique(),
      }));
      expect(children.loggedExercise!.deletedAt, path).not.toBeNull();
      expect(children.set!.deletedAt, path).not.toBeNull();
    }
  });

  test("a delete the server receives before the record still wins when the record arrives", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    // After a partial account wipe, one device deletes a workout the server
    // no longer has; then another device re-uploads it.
    const tombstoned = await client.mutation(api.sync.tombstone, {
      entityKind: "workoutSessions",
      clientId: "session-1",
      deletedAt: now - 120,
    });
    const reupload = await client.mutation(api.sync.upsertWorkoutSession, {
      record: session(now - 600, { title: "Re-uploaded" }),
    });

    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    expect(tombstoned).toMatchObject({ status: "tombstoned" });
    expect(reupload.status).toBe("ignored_stale");
    expect(changes.workoutSessions[0]).toMatchObject({ deletedAt: now - 120, title: "Re-uploaded" });
    expect(changes.workoutSessions[0].updatedAt).toBeGreaterThan(now - 600);
  });

  test("an idle installed build holding a fast clock's copy adopts a current build's delete of it", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    // After a partial cloud wipe, device B still holds a copy stamped a month
    // ahead. A current build that saw it deletes it, stamping above it.
    const deviceBCopy = session(now + month);
    await client.mutation(api.sync.tombstone, {
      entityKind: "workoutSessions",
      clientId: "session-1",
      deletedAt: now + month + 0.001,
    });
    const placeholder = (await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors }))
      .workoutSessions[0];
    expect(placeholder.deletedAt).toBe(now);
    expect(legacyClientAdopts(deviceBCopy, placeholder)).toBe(true);
  });

  test("an idle installed build adopts a delete the server received before the record", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    // Device B still holds the workout from before a partial cloud wipe.
    const deviceBCopy = session(now - 600);
    await client.mutation(api.sync.tombstone, {
      entityKind: "workoutSessions",
      clientId: "session-1",
      deletedAt: now - 120,
    });
    const placeholder = (await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors }))
      .workoutSessions[0];
    expect(placeholder.deletedAt).toBe(now - 120);
    expect(legacyClientAdopts(deviceBCopy, placeholder)).toBe(true);
  });

  test("a large workout's cascade reaches a client that pulls in small pages", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    await seedWorkout(client);
    for (let index = 2; index <= 30; index++) {
      await client.mutation(api.sync.upsertLoggedSet, {
        record: set(now - 600, { clientId: `logged-set-${index}`, orderIndex: index }),
      });
    }
    await client.mutation(api.sync.tombstone, {
      entityKind: "workoutSessions",
      clientId: "session-1",
      deletedAt: now - 300,
    });

    const seen = new Map<string, number | null>();
    let cursors = { ...zeroCursors };
    for (let page = 0; page < 40; page++) {
      const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors, limit: 4 });
      for (const row of changes.loggedSets) seen.set(row.clientId, row.deletedAt);
      cursors = { ...cursors, ...changes.cursors };
      if (!Object.values(changes.hasMore).some(Boolean)) break;
    }
    expect(seen.size).toBe(30);
    expect([...seen.values()].every((deletedAt) => deletedAt === now - 300)).toBe(true);
  });

  test("rejections carry a stable code", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    await seedWorkout(client);
    await expect(
      client.mutation(api.sync.upsertLoggedSet, {
        record: set(now - 60, { clientId: "logged-set-2", loggedExerciseClientId: "missing" }),
      }),
    ).rejects.toMatchObject({ data: { code: "missingParent" } });
  });

  test("an upload of an older deleted copy does not change a tombstone", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    await seedWorkout(client);
    const tombstoned = await client.mutation(api.sync.tombstone, {
      entityKind: "loggedSets",
      clientId: "logged-set-1",
      deletedAt: now - 300,
    });

    const result = await client.mutation(api.sync.upsertLoggedSet, {
      record: set(now - 400, { deletedAt: now - 400 }),
    });
    expect(result).toMatchObject({ status: "ignored_stale", serverUpdatedAt: (tombstoned as { serverUpdatedAt: number }).serverUpdatedAt });
  });
});

describe("#98 client clocks", () => {
  test("a record stamped a month ahead can still be edited from a correct clock", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    // Device A's clock is a month fast.
    const deviceAWrite = exercise(now + month, { name: "Bench" });
    await client.mutation(api.sync.upsertExercise, { record: deviceAWrite });

    vi.setSystemTime((now + minute) * 1000);
    const result = await client.mutation(api.sync.upsertExercise, {
      record: exercise(now + minute, { name: "Bench Press" }),
    });

    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    expect(result.status).toBe("updated");
    expect(changes.exercises[0].name).toBe("Bench Press");
    // Device A, running an installed build, adopts the edit too.
    expect(legacyClientAdopts(deviceAWrite, changes.exercises[0])).toBe(true);
  });

  test("a record stamped a month ahead can still be deleted from a correct clock", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    await client.mutation(api.sync.upsertExercise, { record: exercise(now + month) });

    vi.setSystemTime((now + minute) * 1000);
    const result = await client.mutation(api.sync.tombstone, {
      entityKind: "exercises",
      clientId: "exercise-1",
      deletedAt: now + minute,
    });

    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    expect(result.status).toBe("tombstoned");
    expect(changes.exercises[0].deletedAt).toBe(now + minute);
    expect(changes.exercises[0].updatedAt).toBeGreaterThan(now + month);
  });

  test("rows already stored with future timestamps are judged by when they were written", async () => {
    const t = convexTest(schema, modules);
    // Written by an older server, which stored the fast clock as is.
    await t.run(async (ctx) => {
      await ctx.db.insert("exercises", {
        ...exercise(now + month, { name: "Bench" }),
        primaryMuscleGroupRaw: "chest",
        ownerTokenIdentifier: owner.tokenIdentifier,
        serverUpdatedAt: (now - 3600) * 1000,
      });
    });

    const result = await t.withIdentity(owner).mutation(api.sync.upsertExercise, {
      record: exercise(now - 60, { name: "Bench Press" }),
    });
    expect(result.status).toBe("updated");
  });

  test("a fast clock still loses to an edit that reached the server later", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    // Device A runs five minutes fast; device B is correct and edits 1 s later.
    await client.mutation(api.sync.upsertExercise, { record: exercise(now + 5 * minute, { name: "A" }) });
    vi.setSystemTime((now + 1) * 1000);
    const result = await client.mutation(api.sync.upsertExercise, { record: exercise(now + 1, { name: "B" }) });

    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    expect(result.status).toBe("updated");
    expect(changes.exercises[0].name).toBe("B");
  });

  test("an honest older edit still loses to a newer one", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    await client.mutation(api.sync.upsertExercise, { record: exercise(now - 60, { name: "Newer" }) });
    const result = await client.mutation(api.sync.upsertExercise, {
      record: exercise(now - 120, { name: "Older offline edit" }),
    });
    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    expect(result.status).toBe("ignored_stale");
    expect(changes.exercises[0].name).toBe("Newer");
  });

  test("after a fast clock's write, a later edit and then a delete both reach that device", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    // The fast device runs an installed build and keeps its own copy.
    const fastDeviceCopy = exercise(now + month, { name: "Bench" });
    await client.mutation(api.sync.upsertExercise, { record: fastDeviceCopy });

    vi.setSystemTime((now + minute) * 1000);
    await client.mutation(api.sync.upsertExercise, { record: exercise(now + minute, { name: "Bench Press" }) });
    const afterEdit = (await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors })).exercises[0];
    expect(legacyClientAdopts(fastDeviceCopy, afterEdit)).toBe(true);

    vi.setSystemTime((now + 2 * minute) * 1000);
    await client.mutation(api.sync.tombstone, {
      entityKind: "exercises",
      clientId: "exercise-1",
      deletedAt: now + 2 * minute,
    });
    const afterDelete = (await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors })).exercises[0];
    expect(afterDelete.deletedAt).toBe(now + 2 * minute);
    expect(legacyClientAdopts(afterEdit, afterDelete)).toBe(true);
  });

  test("a retry of an upload the server ignored is still ignored when it arrives later", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    // Two fast clocks write in the same server millisecond; the smaller
    // timestamp loses, and its device never hears back.
    await client.mutation(api.sync.upsertExercise, { record: exercise(now + 2000, { name: "Winner" }) });
    const loser = exercise(now + 1000, { name: "Loser" });
    expect((await client.mutation(api.sync.upsertExercise, { record: loser })).status).toBe("ignored_stale");

    vi.setSystemTime((now + 1) * 1000);
    const retry = await client.mutation(api.sync.upsertExercise, { record: loser });

    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    expect(retry.status).toBe("ignored_stale");
    expect(changes.exercises[0].name).toBe("Winner");
  });

  test("a retried upload stays recognized after many later edits", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const deviceAUpload = exercise(now + month, { name: "A" });
    await client.mutation(api.sync.upsertExercise, { record: deviceAUpload });
    for (let edit = 1; edit <= 20; edit++) {
      vi.setSystemTime((now + edit) * 1000);
      await client.mutation(api.sync.upsertExercise, {
        record: exercise(now + month + edit * 0.001, { name: `B${edit}` }),
      });
    }

    vi.setSystemTime((now + 30) * 1000);
    const retry = await client.mutation(api.sync.upsertExercise, { record: deviceAUpload });

    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    expect(retry.status).toBe("ignored_stale");
    expect(changes.exercises[0].name).toBe("B20");
  });

  test("a retried upload cannot undo the edit that replaced it", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    // Device A's clock is a month fast. Its upload applies, but the response is lost.
    const deviceAUpload = exercise(now + month, { name: "A" });
    await client.mutation(api.sync.upsertExercise, { record: deviceAUpload });

    // Device B pulls A's version and edits it.
    vi.setSystemTime((now + 1) * 1000);
    const replacing = await client.mutation(api.sync.upsertExercise, {
      record: exercise(now + month + 0.001, { name: "B" }),
    });
    expect(replacing.status).toBe("updated");

    // Device A retries the same upload.
    vi.setSystemTime((now + 2) * 1000);
    const retry = await client.mutation(api.sync.upsertExercise, { record: deviceAUpload });

    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    expect(retry.status).toBe("ignored_stale");
    expect(changes.exercises[0].name).toBe("B");
  });

  test("an edit in the same millisecond as the version it replaced still wins", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    await client.mutation(api.sync.upsertExercise, { record: exercise(now, { name: "First" }) });
    // A current build stamps 1 ms above what it saw, even with no time passing.
    const result = await client.mutation(api.sync.upsertExercise, {
      record: exercise(now + 0.001, { name: "Second" }),
    });
    expect(result.status).toBe("updated");
  });

  test("a current build's edit wins over a version from a faster clock", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const faster = now + 45 * 24 * 3600;
    const stored = await client.mutation(api.sync.upsertExercise, { record: exercise(faster, { name: "Faster" }) });
    vi.setSystemTime((now + minute) * 1000);
    // Current builds stamp an edit above the version it replaces.
    const result = await client.mutation(api.sync.upsertExercise, {
      record: exercise(faster + 0.001, { name: "Fast", baseUpdatedAt: stored.updatedAt }),
    });
    expect(result.status).toBe("updated");
  });

  test("a current build's edit wins after seeing the stored version, even from a dead clock", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const stored = await client.mutation(api.sync.upsertExercise, { record: exercise(now - 60, { name: "Bench" }) });
    // A dead clock reads 2001, far below the version it replaces.
    const deadClock = Date.UTC(2001, 0, 1) / 1000;
    const result = await client.mutation(api.sync.upsertExercise, {
      record: exercise(deadClock, { name: "Bench Press", baseUpdatedAt: stored.updatedAt }),
    });
    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    expect(result.status).toBe("updated");
    expect(changes.exercises[0].name).toBe("Bench Press");
    // Still above the old version, for installed builds holding it.
    expect(changes.exercises[0].updatedAt).toBeGreaterThan(now - 60);
  });

  test("a late retry from a current build with a fast clock cannot undo a newer edit", async () => {
    for (const editor of ["current", "installed"] as const) {
      const client = convexTest(schema, modules).withIdentity(owner);
      const original = await client.mutation(api.sync.upsertExercise, { record: exercise(now - 100, { name: "Original" }) });
      // Device F runs a current build five minutes fast. Its upload applies,
      // but the response is lost.
      const deviceFUpload = exercise(now + 300, { name: "F", baseUpdatedAt: original.updatedAt });
      const applied = await client.mutation(api.sync.upsertExercise, { record: deviceFUpload });
      expect(applied.status).toBe("updated");

      // Device H, with a correct clock, sees F's version and edits it.
      vi.setSystemTime((now + 60) * 1000);
      const deviceHEdit =
        editor === "current"
          ? exercise(applied.updatedAt + 0.001, { name: "H", baseUpdatedAt: applied.updatedAt })
          : exercise(now + 60, { name: "H" });
      expect((await client.mutation(api.sync.upsertExercise, { record: deviceHEdit })).status).toBe("updated");

      // F retries long after real time passed its stamp.
      vi.setSystemTime((now + 600) * 1000);
      const retry = await client.mutation(api.sync.upsertExercise, { record: deviceFUpload });
      const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
      expect(retry.status, editor).toBe("ignored_stale");
      expect(changes.exercises[0].name, editor).toBe("H");
      vi.setSystemTime(now * 1000);
    }
  });

  test("a current build's retried re-send of an unchanged record cannot undo a newer edit", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    // An installed build with a fast clock wrote the stored version.
    const fast = await client.mutation(api.sync.upsertExercise, { record: exercise(now + 1000, { name: "Fast" }) });
    // A current build re-sends that version unchanged, as it does for a parent
    // the server reported missing. It applies as a duplicate; the response is lost.
    const resend = exercise(now + 1000, { name: "Fast", baseUpdatedAt: fast.updatedAt });
    expect((await client.mutation(api.sync.upsertExercise, { record: resend })).status).toBe("ignored_stale");
    // An installed build with a correct clock edits it.
    vi.setSystemTime((now + 1) * 1000);
    expect((await client.mutation(api.sync.upsertExercise, { record: exercise(now + 1, { name: "Honest" }) })).status).toBe("updated");

    // The re-send's retry carries no edit, so it cannot replace the newer one.
    const retry = await client.mutation(api.sync.upsertExercise, { record: resend });
    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    expect(retry.status).toBe("ignored_stale");
    expect(changes.exercises[0].name).toBe("Honest");
  });

  test("limitation: an installed build's retry can win again once its clock skew has passed", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    await client.mutation(api.sync.upsertExercise, { record: exercise(now - 100, { name: "Original" }) });
    // Installed build F runs five minutes fast. Its upload applies; the
    // response is lost.
    const deviceFUpload = exercise(now + 300, { name: "F" });
    expect((await client.mutation(api.sync.upsertExercise, { record: deviceFUpload })).status).toBe("updated");
    // H edits in the gap between F's pull and F's retry.
    vi.setSystemTime((now + 60) * 1000);
    await client.mutation(api.sync.upsertExercise, { record: exercise(now + 60, { name: "H" }) });
    // Once real time passes F's stamp, the retry carries no sign it is one.
    // (F normally pulls H's version before retrying, which avoids this.)
    vi.setSystemTime((now + 600) * 1000);
    const retry = await client.mutation(api.sync.upsertExercise, { record: deviceFUpload });
    expect(retry.status).toBe("updated");
  });

  test("limitation: a current build with a fast clock outranks concurrent edits until real time passes its stamp", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const original = await client.mutation(api.sync.upsertExercise, { record: exercise(now - 1000, { name: "Original" }) });
    // Device A runs a current build a month fast and edits after seeing the original.
    await client.mutation(api.sync.upsertExercise, {
      record: exercise(now + month, { name: "A", baseUpdatedAt: original.updatedAt }),
    });
    // Device B, offline with a correct clock, also edited the original, later in real time.
    vi.setSystemTime((now + 7200) * 1000);
    const deviceB = await client.mutation(api.sync.upsertExercise, {
      record: exercise(now + 3600, { name: "B", baseUpdatedAt: original.updatedAt }),
    });
    // The ordering time keeps A's raw stamp so that A's retries can never win
    // twice. The same upload from an installed build would win.
    expect(deviceB.status).toBe("ignored_stale");
  });

  test("a delete that reaches the server before its workout also deletes children left without it", async () => {
    const t = convexTest(schema, modules);
    // An older server left a logged exercise whose workout row is missing.
    await t.run(async (ctx) => {
      await ctx.db.insert("loggedExercises", {
        ...loggedExercise(now - 600, { sessionClientId: "session-1" }),
        ownerTokenIdentifier: owner.tokenIdentifier,
        serverUpdatedAt: (now - 600) * 1000,
      } as never);
    });
    await t.withIdentity(owner).mutation(api.sync.tombstone, {
      entityKind: "workoutSessions",
      clientId: "session-1",
      deletedAt: now - 60,
    });
    const child = await t.run(async (ctx) => await ctx.db.query("loggedExercises").unique());
    expect(child!.deletedAt).toBe(now - 60);
  });

  test("limitation: an installed build re-sending a pulled version can revert an edit made within a few seconds of clock skew", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    // A device ten seconds fast wrote V. Installed build B pulled V, which
    // overwrote B's own pending edit, so B will re-send V.
    const version = exercise(now + 10, { name: "V" });
    const stored = await client.mutation(api.sync.upsertExercise, { record: version });
    // A current build edits V two seconds later.
    vi.setSystemTime((now + 2) * 1000);
    await client.mutation(api.sync.upsertExercise, {
      record: exercise(now + 10.001, { name: "C", baseUpdatedAt: stored.updatedAt }),
    });
    // B's re-send arrives after real time passed V's stamp. Without a base it
    // is judged on its effective time, which is now later than C's arrival.
    vi.setSystemTime((now + 20) * 1000);
    const resend = await client.mutation(api.sync.upsertExercise, { record: version });
    expect(resend.status).toBe("updated");
  });

  test("limitation: an installed build with a fast clock cannot replace a version from a faster one", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    await client.mutation(api.sync.upsertExercise, { record: exercise(now + 45 * 24 * 3600, { name: "Faster" }) });
    vi.setSystemTime((now + minute) * 1000);
    // Indistinguishable from a late retry of an upload the server already
    // processed, so it loses until its clock passes the stored timestamp.
    const result = await client.mutation(api.sync.upsertExercise, {
      record: exercise(now + month + minute, { name: "Fast" }),
    });
    expect(result.status).toBe("ignored_stale");
  });

  test("upload results report the stored version for the next edit's base", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const inserted = await client.mutation(api.sync.upsertExercise, { record: exercise(now - 60) });
    expect(inserted).toMatchObject({ status: "inserted", updatedAt: now - 60 });
    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    expect(changes.exercises[0]).not.toHaveProperty("baseUpdatedAt");
  });

  test("an edit in a burst of writes within one millisecond still wins", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const raw = now + month;
    expect((await client.mutation(api.sync.upsertExercise, { record: exercise(raw, { name: "1" }) })).status).toBe("inserted");
    expect((await client.mutation(api.sync.upsertExercise, { record: exercise(raw + 0.001, { name: "2" }) })).status).toBe("updated");
    expect((await client.mutation(api.sync.upsertExercise, { record: exercise(raw + 0.002, { name: "3" }) })).status).toBe("updated");
  });

  test("an unchanged upload whose timestamp lost precision is not a new write", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const stored = await client.mutation(api.sync.upsertExercise, { record: exercise(now - 60) });
    const roundTripped = await client.mutation(api.sync.upsertExercise, {
      record: exercise(now - 60 + 1e-7),
    });
    expect(roundTripped).toMatchObject({ status: "ignored_stale", serverUpdatedAt: stored.serverUpdatedAt });
  });

  test("a future deletion time is clamped to server time", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    await client.mutation(api.sync.upsertExercise, { record: exercise(now - 60) });
    await client.mutation(api.sync.tombstone, {
      entityKind: "exercises",
      clientId: "exercise-1",
      deletedAt: now + month,
    });
    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    expect(changes.exercises[0].deletedAt).toBe(now);
  });
});

describe("#480 field-scoped logged exercise uploads", () => {
  type Client = ReturnType<ReturnType<typeof convexTest>["withIdentity"]>;

  // Seeds a workout and returns the logged exercise's stored version, the base
  // both devices last pulled.
  async function seedPulledWorkout(client: Client): Promise<number> {
    await seedWorkout(client);
    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    return changes.loggedExercises[0].updatedAt;
  }

  async function storedLoggedExercise(client: Client) {
    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    return changes.loggedExercises[0];
  }

  test("a reorder from an offline device keeps another device's newer note", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const pulled = await seedPulledWorkout(client);

    // Device B edits the note and syncs.
    const deviceB = await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 300, { notes: "Pause reps", baseUpdatedAt: pulled, fieldScope: "content" }),
    });
    expect(deviceB.status).toBe("updated");

    // Device A, offline with the old note, reorders later and reconnects.
    const deviceAReorder = loggedExercise(now - 60, {
      orderIndex: 1,
      supersetGroupID: "group-1",
      baseUpdatedAt: pulled,
      fieldScope: "layout",
    });
    const result = await client.mutation(api.sync.upsertLoggedExercise, { record: deviceAReorder });
    const stored = await storedLoggedExercise(client);

    expect(stored.notes).toBe("Pause reps");
    expect(stored.orderIndex).toBe(1);
    expect(stored.supersetGroupID).toBe("group-1");
    // A doesn't hold the merged record, so it pulls it, and the merge
    // outranks A's copy for any build holding it.
    expect(result.status).toBe("ignored_stale");
    expect(stored.updatedAt).toBeGreaterThan(deviceAReorder.updatedAt);
  });

  test("a reorder from a device with no base yet keeps another device's newer note", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const pulled = await seedPulledWorkout(client);
    await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 300, { notes: "Pause reps", baseUpdatedAt: pulled, fieldScope: "content" }),
    });

    // Device A upgraded from a build that kept no base and reordered before
    // its first sync.
    const result = await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 60, {
        orderIndex: 1, baseUpdatedAt: null, fieldScope: "layout", pendingCreateUpdatedAt: pulled,
      }),
    });
    const stored = await storedLoggedExercise(client);

    expect(stored.notes).toBe("Pause reps");
    expect(stored.orderIndex).toBe(1);
    expect(result.status).toBe("ignored_stale");
  });

  test.each([
    { remote: now - 200, expectedOrder: 1 },
    { remote: now - 30, expectedOrder: 2 },
  ])("the pending note survives when position $expectedOrder wins", async ({ remote, expectedOrder }) => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const pulled = await seedPulledWorkout(client);
    await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(remote, { orderIndex: 2, baseUpdatedAt: pulled, fieldScope: "layout" }),
    });
    // The create arrived, but its reply was lost. The installed build edited
    // the note at -300 and left the entry as a create.
    const reorder = loggedExercise(now - 60, {
      orderIndex: 1, notes: "Unsent", baseUpdatedAt: null, fieldScope: "layout", pendingCreateUpdatedAt: now - 300,
    });
    const result = await client.mutation(api.sync.upsertLoggedExercise, { record: reorder });
    expect(await storedLoggedExercise(client)).toMatchObject({ notes: "Unsent", orderIndex: expectedOrder });
    expect(result.status).toBe(expectedOrder === 1 ? "updated" : "ignored_stale");
    // The reorder must not give the old note its own later timestamp.
    await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 150, { notes: "Newer", baseUpdatedAt: null, fieldScope: "content" }),
    });
    expect(await storedLoggedExercise(client)).toMatchObject({ notes: "Newer", orderIndex: expectedOrder });
  });

  test.each([
    { scenario: "a merged reorder", notes: "Old" },
    { scenario: "a superseded reorder", reorder: true },
    { scenario: "exercise deletion", deletion: { entityKind: "loggedExercises" as const, clientId: "logged-exercise-1" } },
    { scenario: "workout deletion", deletion: { entityKind: "workoutSessions" as const, clientId: "session-1" } },
  ])(
    "a pending 1.5.1 create cannot replay a pulled note after $scenario", async ({ notes = "", reorder, deletion }) => {
      const client = convexTest(schema, modules).withIdentity(owner);
      const base = await seedPulledWorkout(client);
      if (notes) {
        await client.mutation(api.sync.upsertLoggedExercise, {
          record: loggedExercise(now - 400, { notes, baseUpdatedAt: base, fieldScope: "content" }),
        });
      }
      // A lost the create reply, pulled B's reorder, then failed to push again.
      const pulled = await client.mutation(api.sync.upsertLoggedExercise, {
        record: loggedExercise(now - 200, { orderIndex: 1, baseUpdatedAt: base, fieldScope: "layout" }),
      });
      // The note on a deleted row is still recoverable via restoreWorkoutAsCopy.
      if (deletion) {
        await client.mutation(api.sync.tombstone, { ...deletion, deletedAt: now - 180 });
      }
      // C's offline note arrives after that pull but predates B's reorder.
      await client.mutation(api.sync.upsertLoggedExercise, {
        record: loggedExercise(now - 300, { notes: "Keep", baseUpdatedAt: base, fieldScope: "content" }),
      });
      if (reorder) {
        await client.mutation(api.sync.upsertLoggedExercise, {
          record: loggedExercise(now - 100, { orderIndex: 4, baseUpdatedAt: base, fieldScope: "layout" }),
        });
      }
      const record = loggedExercise(now - 60, {
        orderIndex: 2, notes, baseUpdatedAt: null, fieldScope: "layout", pendingCreateUpdatedAt: pulled.updatedAt,
      });
      const result = await client.mutation(api.sync.upsertLoggedExercise, { record });
      const merged = await storedLoggedExercise(client);
      expect(merged).toMatchObject({ notes: "Keep", orderIndex: 2, deletedAt: deletion ? now - 180 : null });
      expect(merged).not.toHaveProperty("publishedVersions");
      expect(result.status).toBe("ignored_stale");
      // Another layout can advance the clock again before A retries.
      await client.mutation(api.sync.upsertLoggedExercise, {
        record: loggedExercise(now - 10, { orderIndex: 3, baseUpdatedAt: base, fieldScope: "layout" }),
      });
      await client.mutation(api.sync.upsertLoggedExercise, { record });
      expect(await storedLoggedExercise(client)).toMatchObject({ notes: "Keep", orderIndex: 3 });
    },
  );

  test("an ungrouped note editor must pull a concurrent superset even when the order is unchanged", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const pulled = await seedPulledWorkout(client);
    await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 300, { supersetGroupID: "pair", baseUpdatedAt: pulled, fieldScope: "layout" }),
    });
    const result = await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 60, {
        notes: "Paused", baseUpdatedAt: null, fieldScope: "content", pendingCreateUpdatedAt: now - 200,
      }),
    });
    expect(result.status).toBe("ignored_stale");
    expect(await storedLoggedExercise(client)).toMatchObject({ notes: "Paused", supersetGroupID: "pair" });
  });

  test("a note edit from an offline device keeps another device's newer reorder", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const pulled = await seedPulledWorkout(client);

    await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 300, { orderIndex: 2, baseUpdatedAt: pulled, fieldScope: "layout" }),
    });
    await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 60, { notes: "Felt strong", baseUpdatedAt: pulled, fieldScope: "content" }),
    });
    const stored = await storedLoggedExercise(client);

    expect(stored.notes).toBe("Felt strong");
    expect(stored.orderIndex).toBe(2);
  });

  test("a reorder made offline before another device's note edit still applies", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const pulled = await seedPulledWorkout(client);

    // B's note edit is later than A's reorder, but touches other fields.
    await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 60, { notes: "Pause reps", baseUpdatedAt: pulled, fieldScope: "content" }),
    });
    await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 300, { orderIndex: 1, baseUpdatedAt: pulled, fieldScope: "layout" }),
    });
    const stored = await storedLoggedExercise(client);

    expect(stored.notes).toBe("Pause reps");
    expect(stored.orderIndex).toBe(1);
  });

  test("an older concurrent reorder still loses to a newer one", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const pulled = await seedPulledWorkout(client);

    await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 60, { orderIndex: 2, baseUpdatedAt: pulled, fieldScope: "layout" }),
    });
    const older = await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 300, { orderIndex: 1, baseUpdatedAt: pulled, fieldScope: "layout" }),
    });

    expect(older.status).toBe("ignored_stale");
    expect((await storedLoggedExercise(client)).orderIndex).toBe(2);
  });

  test("a matching reorder at the note's timestamp still outranks an older conflicting reorder", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const pulled = await seedPulledWorkout(client);
    const reorder = (updatedAt: number, orderIndex: number) =>
      client.mutation(api.sync.upsertLoggedExercise, {
        record: loggedExercise(updatedAt, { orderIndex, baseUpdatedAt: pulled, fieldScope: "layout" }),
      });

    // B reorders, then edits its note. Only the note has the later timestamp.
    const first = await reorder(now - 450, 1);
    await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 300, {
        orderIndex: 1, notes: "Pause reps", baseUpdatedAt: first.updatedAt, fieldScope: "content",
      }),
    });

    // A independently chooses the same layout at the time of B's note.
    // C reconnects last with a conflicting reorder made before A's.
    await reorder(now - 300, 1);
    await reorder(now - 400, 2);
    expect(await storedLoggedExercise(client)).toMatchObject({ orderIndex: 1, notes: "Pause reps" });
  });

  test("a retried reorder cannot undo the reorder that replaced it", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const pulled = await seedPulledWorkout(client);
    await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 300, { notes: "Pause reps", baseUpdatedAt: pulled, fieldScope: "content" }),
    });
    // A's reorder applies over B's note; the response is lost.
    const deviceAReorder = loggedExercise(now - 60, { orderIndex: 1, baseUpdatedAt: pulled, fieldScope: "layout" });
    await client.mutation(api.sync.upsertLoggedExercise, { record: deviceAReorder });
    // C pulls the merge and reorders again.
    const merged = await storedLoggedExercise(client);
    vi.setSystemTime((now + minute) * 1000);
    await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(merged.updatedAt + 0.001, {
        notes: "Pause reps",
        orderIndex: 3,
        baseUpdatedAt: merged.updatedAt,
        fieldScope: "layout",
      }),
    });

    const retry = await client.mutation(api.sync.upsertLoggedExercise, { record: deviceAReorder });
    const stored = await storedLoggedExercise(client);
    expect(retry.status).toBe("ignored_stale");
    expect(stored.orderIndex).toBe(3);
    expect(stored.notes).toBe("Pause reps");
  });

  test("a scoped upload whose other fields match the stored record is taken as sent", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const pulled = await seedPulledWorkout(client);
    const reorder = loggedExercise(now - 60, { orderIndex: 1, baseUpdatedAt: pulled, fieldScope: "layout" });

    const result = await client.mutation(api.sync.upsertLoggedExercise, { record: reorder });
    expect(result).toMatchObject({ status: "updated", updatedAt: now - 60 });
    // Its retry is a duplicate.
    expect((await client.mutation(api.sync.upsertLoggedExercise, { record: reorder })).status).toBe("ignored_stale");
    expect((await storedLoggedExercise(client)).updatedAt).toBe(now - 60);
  });

  test("an installed build's whole-record upload still replaces every field", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const pulled = await seedPulledWorkout(client);
    await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 300, { orderIndex: 1, baseUpdatedAt: pulled, fieldScope: "layout" }),
    });

    const installed = loggedExercise(now - 60, { notes: "Installed", orderIndex: 4 });
    const result = await client.mutation(api.sync.upsertLoggedExercise, { record: installed });
    const stored = await storedLoggedExercise(client);
    expect(result.status).toBe("updated");
    expect(stored.notes).toBe("Installed");
    expect(stored.orderIndex).toBe(4);
    expect(legacyClientAdopts({ updatedAt: now - 300 }, stored)).toBe(true);
  });

  test("a whole-record upload must still beat a newer reorder", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    const pulled = await seedPulledWorkout(client);
    await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 60, { orderIndex: 1, baseUpdatedAt: pulled, fieldScope: "layout" }),
    });

    const concurrent = await client.mutation(api.sync.upsertLoggedExercise, {
      record: loggedExercise(now - 300, { notes: "Older", baseUpdatedAt: pulled }),
    });
    const stored = await storedLoggedExercise(client);
    expect(concurrent.status).toBe("ignored_stale");
    expect(stored.orderIndex).toBe(1);
    expect(stored.notes).toBe("");
  });

  test("a scoped upload of a record the server lacks stores the whole record", async () => {
    const client = convexTest(schema, modules).withIdentity(owner);
    await client.mutation(api.sync.upsertExercise, { record: exercise(now - 600) });
    await client.mutation(api.sync.upsertWorkoutSession, { record: session(now - 600) });
    // A placeholder tombstone holds no fields of its own yet.
    await client.mutation(api.sync.tombstone, {
      entityKind: "loggedExercises",
      clientId: "logged-exercise-2",
      deletedAt: now - 120,
    });

    for (const clientId of ["logged-exercise-1", "logged-exercise-2"]) {
      await client.mutation(api.sync.upsertLoggedExercise, {
        record: loggedExercise(now - 60, {
          clientId,
          notes: "Kept",
          orderIndex: 1,
          baseUpdatedAt: null,
          pendingCreateUpdatedAt: now - 600,
          fieldScope: "layout",
        }),
      });
    }
    const changes = await client.mutation(api.sync.fetchChangesOnce, { cursors: zeroCursors });
    expect(changes.loggedExercises).toHaveLength(2);
    for (const stored of changes.loggedExercises) {
      expect(stored).toMatchObject({ notes: "Kept", orderIndex: 1 });
      expect(stored).not.toHaveProperty("fieldScope");
      expect(stored).not.toHaveProperty("pendingCreateUpdatedAt");
    }
  });
});

describe("merge rule", () => {
  const stored = { updatedAt: now - 60, deletedAt: null, serverUpdatedAt: (now - 60) * 1000 };

  test("the effective stored time never exceeds the time the row was written", () => {
    expect(effectiveStoredTime({ ...stored, updatedAt: now + month })).toBe(now - 60);
  });

  test("an exact duplicate is ignored without a write", () => {
    expect(
      decideUpsert(stored, { updatedAt: now - 60, deletedAt: null }, {
        nowSeconds: now,
        sameContent: true,
        parentDeletedAt: null,
      }),
    ).toEqual({ action: "ignore" });
  });

  test("a deletion is never undone, whatever the timestamps", () => {
    const tombstone = { ...stored, deletedAt: now - 60 };
    for (const updatedAt of [now - 3600, now - 60, now, now + month]) {
      const decision = decideUpsert(tombstone, { updatedAt, deletedAt: null }, {
        nowSeconds: now,
        sameContent: false,
        parentDeletedAt: null,
      });
      expect(decision.action === "ignore" || decision.deletedAt === now - 60).toBe(true);
    }
  });
});
