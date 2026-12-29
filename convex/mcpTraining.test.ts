import { convexTest } from "convex-test";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import type { Doc } from "./_generated/dataModel";
import schema from "./schema";

// The read tools, called as an assistant calls them. Sign-in itself is covered by
// mcp.test.ts, so here every token "oat_<user>" simply belongs to that user.

const modules = import.meta.glob("./**/*.{ts,js}");
const issuer = "https://clerk.example.com";
const resource = "https://mcp.example.com/mcp";

beforeEach(() => {
  vi.stubEnv("CLERK_JWT_ISSUER_DOMAIN", issuer);
  vi.stubEnv("CLERK_SECRET_KEY", "sk_test_example");
  vi.stubEnv("MCP_RESOURCE_URL", resource);
  vi.stubGlobal("fetch", async (_url: string, init?: RequestInit) =>
    Response.json({
      object: "clerk_idp_oauth_access_token",
      id: "oat_id",
      client_id: "https://claude.ai/oauth/client.json",
      type: "oauth:access_token",
      subject: JSON.parse(String(init?.body)).access_token.replace("oat_", ""),
      scopes: ["openid"],
      revoked: false,
      revocation_reason: null,
      expired: false,
      expiration: Math.floor(Date.now() / 1000) + 3600,
      created_at: 1,
      updated_at: 1,
      aud: [resource],
    }),
  );
});

afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
});

function testDb() {
  return convexTest(schema, modules);
}
type TestDb = ReturnType<typeof testDb>;

async function call(t: TestDb, name: string, args: object = {}, user = "a") {
  const response = await t.fetch("/mcp", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Accept: "application/json, text/event-stream",
      "MCP-Protocol-Version": "2025-11-25",
      Authorization: `Bearer oat_${user}`,
    },
    body: JSON.stringify({
      jsonrpc: "2.0",
      id: 1,
      method: "tools/call",
      params: { name, arguments: args },
    }),
  });
  expect(response.status).toBe(200);
  const body = await response.text();
  const data = body.split("\n").find((line) => line.startsWith("data: "));
  return JSON.parse(data ? data.slice("data: ".length) : body).result;
}

/** The tool's data, failing the test if the tool reported an error. */
async function read(t: TestDb, name: string, args: object = {}, user = "a") {
  const result = await call(t, name, args, user);
  expect(result.isError, JSON.stringify(result.content)).toBeFalsy();
  return result.structuredContent;
}

type Fields<Table extends "exercises" | "workoutSessions" | "loggedExercises" | "loggedSets"> =
  Partial<Omit<Doc<Table>, "_id" | "_creationTime">>;

const synced = (user: string) => ({
  ownerTokenIdentifier: `${issuer}|${user}`,
  createdAt: 1,
  updatedAt: 1,
  deletedAt: null,
  serverUpdatedAt: 1,
});

function addExercise(t: TestDb, clientId: string, fields: Fields<"exercises"> = {}, user = "a") {
  return t.run((ctx) =>
    ctx.db.insert("exercises", {
      ...synced(user),
      clientId,
      seedIdentifier: null,
      name: clientId,
      categoryRaw: "strength",
      equipmentRaw: "barbell",
      primaryMuscleRaw: "Chest",
      primaryMuscleGroupRaw: "chest",
      notes: "",
      isArchived: false,
      isSeeded: false,
      ...fields,
    }),
  );
}

type LoggedInput = Fields<"loggedExercises"> & { sets: Fields<"loggedSets">[] };

/** A completed workout and everything in it. */
function addWorkout(
  t: TestDb,
  clientId: string,
  startedAt: string,
  logged: LoggedInput[] = [],
  fields: Fields<"workoutSessions"> = {},
  user = "a",
) {
  return t.run(async (ctx) => {
    await ctx.db.insert("workoutSessions", {
      ...synced(user),
      clientId,
      title: "Workout",
      startedAt: Date.parse(startedAt) / 1000, // The phone syncs epoch seconds.
      endedAt: null,
      durationSeconds: 3600,
      notes: "",
      referenceNotes: null,
      statusRaw: "completed",
      sourceRaw: "blank",
      sourceSessionID: null,
      healthLinkID: null,
      ...fields,
    });
    for (const [index, { sets, ...exercise }] of logged.entries()) {
      const loggedId = `${clientId}-${index}`;
      await ctx.db.insert("loggedExercises", {
        ...synced(user),
        clientId: loggedId,
        sessionClientId: clientId,
        exerciseClientId: "bench",
        orderIndex: index,
        exerciseSnapshotName: "Bench Press",
        exerciseSnapshotEquipmentRaw: "barbell",
        exerciseSnapshotPrimaryMuscleGroupRaw: "chest",
        hasSnapshotMetadata: true,
        notes: "",
        referenceNotes: null,
        ...exercise,
      });
      for (const [setIndex, set] of sets.entries()) {
        await ctx.db.insert("loggedSets", {
          ...synced(user),
          clientId: `${loggedId}-${setIndex}`,
          loggedExerciseClientId: loggedId,
          orderIndex: setIndex,
          weight: null,
          reps: null,
          rpe: null,
          kindRaw: "working",
          isCompleted: true,
          completedAt: null,
          notes: "",
          healthLinkID: null,
          ...set,
        });
      }
    }
  });
}

function addTemplate(t: TestDb, name: string, exerciseIds: (string | null)[], user = "a") {
  return t.run((ctx) =>
    ctx.db.insert("workoutTemplates", {
      ...synced(user),
      clientId: name,
      name,
      entries: exerciseIds.map((exerciseClientId, index) => ({
        id: `${index}`,
        exerciseClientId,
        exerciseSnapshotName: "Saved Name",
        exerciseSnapshotEquipmentRaw: "smithMachine",
        exerciseSnapshotPrimaryMuscleGroupRaw: "upperBack",
        supersetGroupID: null,
      })),
    }),
  );
}

function setWeightUnit(t: TestDb, weightUnitRaw: "pounds" | "kilograms") {
  return t.run((ctx) =>
    ctx.db.insert("userSettings", {
      ...synced("a"),
      clientId: "settings",
      weightUnitRaw,
      defaultRestTimerSeconds: 90,
      hasCompletedOnboarding: true,
    }),
  );
}

const ids = (items: { id: string }[]) => items.map(({ id }) => id);

describe("every read tool", () => {
  const calls: [string, object][] = [
    ["list_exercises", { includeArchived: true }],
    ["list_workouts", {}],
    ["get_workouts", { workoutIds: ["w1"] }],
    ["get_exercise_history", { exerciseId: "bench" }],
    ["list_templates", {}],
  ];

  async function accountA() {
    const t = testDb();
    await addExercise(t, "bench");
    await addWorkout(t, "w1", "2026-12-01T12:00:00Z", [{ sets: [{ reps: 5, weight: 100 }] }]);
    await addTemplate(t, "Push", ["bench"]);
    return t;
  }

  test.each(calls)("%s never returns another account's data", async (name, args) => {
    const t = await accountA();
    expect(JSON.stringify(await call(t, name, args, "a"))).toMatch(/bench/i);

    const other = JSON.stringify(
      await call(t, name, { ...args, ownerTokenIdentifier: `${issuer}|a` }, "b"),
    );
    expect(other).not.toMatch(/bench|push/i);
  });

  test.each(calls)("%s refuses an account that is being deleted", async (name, args) => {
    const t = await accountA();
    await t.run((ctx) =>
      ctx.db.insert("accountDeletionMarkers", {
        ownerTokenIdentifier: `${issuer}|a`,
        cancellationToken: "cancel",
        createdAt: Date.now(),
        phaseRaw: "deleting",
      }),
    );

    const result = await call(t, name, args);
    expect(result.isError).toBe(true);
    expect(result.content[0].text).toContain("being deleted");
  });
});

describe("list_exercises", () => {
  test("lists the library as the app does, with archived exercises only on request", async () => {
    const t = testDb();
    await addExercise(t, "squat", { name: "Squat", equipmentRaw: "smithMachine" });
    await addExercise(t, "row", {
      name: "Row",
      primaryMuscleGroupRaw: "other",
      primaryMuscleRaw: "Upper back",
    });
    await addExercise(t, "old", { name: "Old", isArchived: true });
    await addExercise(t, "gone", { deletedAt: 5 });

    const { exercises } = await read(t, "list_exercises");
    expect(exercises).toEqual([
      expect.objectContaining({ id: "row", muscleGroup: "Upper back" }),
      expect.objectContaining({ id: "squat", equipment: "Smith Machine", muscleGroup: "Chest" }),
    ]);
    const all = await read(t, "list_exercises", { includeArchived: true });
    expect(ids(all.exercises)).toEqual(["old", "row", "squat"]);
  });

  test("finds an exercise however the person phrases it", async () => {
    const t = testDb();
    await addExercise(t, "rdl", { name: "Romanian Deadlift" });
    await addExercise(t, "bench", { name: "Bench Press" });

    const found = async (search: string) =>
      ids((await read(t, "list_exercises", { search })).exercises);
    expect(await found("Romanian deadlifts")).toEqual(["rdl"]);
    expect(await found("barbell bench")).toEqual(["bench"]);
    expect(await found("curl")).toEqual([]);
  });

  test("pages through the whole library", async () => {
    const t = testDb();
    for (const id of ["a", "b", "c"]) {
      await addExercise(t, id);
    }
    const first = await read(t, "list_exercises", { limit: 2 });
    const second = await read(t, "list_exercises", { limit: 2, cursor: first.nextCursor });

    expect(ids(first.exercises)).toEqual(["a", "b"]);
    expect(ids(second.exercises)).toEqual(["c"]);
    expect(second.nextCursor).toBeNull();
  });
});

test("says so when the library is too big to search, and keeps the newest exercises", async () => {
  const t = testDb();
  await addExercise(t, "newest", { serverUpdatedAt: 5000 });
  await t.run(async (ctx) => {
    const [{ _id, _creationTime, ...row }] = await ctx.db.query("exercises").take(1);
    for (let i = 0; i < 2000; i += 1) {
      await ctx.db.insert("exercises", { ...row, clientId: `e${i}`, name: "x", serverUpdatedAt: i });
    }
  });

  const page = await read(t, "list_exercises", { search: "newest" });
  expect(ids(page.exercises)).toEqual(["newest"]);
  expect(page.isTruncated).toBe(true);
});

describe("a workout with far more rows than usual", () => {
  const reads = [
    ["list_workouts", {}],
    ["get_workouts", { workoutIds: ["w1"] }],
    ["get_exercise_history", { exerciseId: "bench" }],
  ] as const;
  const many = <Row>(length: number, row: Row) => Array.from({ length }, () => row);

  test("deleted sets don't crowd out the ones that are left", async () => {
    const t = testDb();
    await addExercise(t, "bench");
    await addWorkout(t, "w1", "2026-12-01T12:00:00Z", [
      { sets: [...many(150, { deletedAt: 5 }), { reps: 8 }] },
    ]);
    const [list, details, history] = await Promise.all(
      reads.map(([name, args]) => read(t, name, args)),
    );
    expect(list.workouts[0].exercises[0].completedSets).toBe(1);
    expect(details.workouts[0].exercises[0].sets).toHaveLength(1);
    expect(history.workouts[0].entries[0].sets).toHaveLength(1);
    expect([list, details, history].map((page) => page.isTruncated)).toEqual([false, false, false]);
  });

  test.each(reads)("%s says when sets were left out", async (name, args) => {
    const t = testDb();
    await addExercise(t, "bench");
    await addWorkout(t, "w1", "2026-12-01T12:00:00Z", [{ sets: many(501, { reps: 8 }) }]);
    expect((await read(t, name, args)).isTruncated).toBe(true);
  });

  test.each(reads.slice(0, 2))("%s says when exercises were left out", async (name, args) => {
    const t = testDb();
    await addWorkout(t, "w1", "2026-12-01T12:00:00Z", many(501, { sets: [] }));
    expect((await read(t, name, args)).isTruncated).toBe(true);
  });

  test("list_templates says when exercises were left out", async () => {
    const t = testDb();
    await addTemplate(t, "Push", many(501, null));
    expect((await read(t, "list_templates")).isTruncated).toBe(true);
  });
});

describe("list_workouts", () => {
  test("shows what History shows, newest first", async () => {
    const t = testDb();
    await addWorkout(t, "older", "2026-12-01T12:00:00Z");
    await addWorkout(t, "newer", "2026-12-02T12:00:00Z", [
      { sets: [{}, {}, { isCompleted: false }, { deletedAt: 5 }] },
      { deletedAt: 5, sets: [{}] },
    ]);
    await addWorkout(t, "deleted", "2026-12-03T12:00:00Z", [], { deletedAt: 5 });
    await addWorkout(t, "discarded", "2026-12-04T12:00:00Z", [], { statusRaw: "discarded" });

    const { workouts } = await read(t, "list_workouts");
    expect(ids(workouts)).toEqual(["newer", "older"]);
    expect(workouts[0]).toMatchObject({
      startedAt: "2026-12-02T12:00:00.000Z",
      durationSeconds: 3600,
      exercises: [{ exerciseId: "bench", name: "Bench Press", completedSets: 2 }],
    });
  });

  test("works out the length from the start and end when none was saved", async () => {
    const t = testDb();
    await addWorkout(t, "w1", "2026-12-01T12:00:00Z", [], {
      durationSeconds: 0,
      endedAt: Date.parse("2026-12-01T12:30:00Z") / 1000,
    });
    const { workouts } = await read(t, "list_workouts");
    expect(workouts[0].durationSeconds).toBe(1800);
  });

  test("filters by date, honoring the person's UTC offset", async () => {
    const t = testDb();
    await addWorkout(t, "nov30", "2026-12-01T05:59:59Z");
    await addWorkout(t, "dec1", "2026-12-01T06:00:00Z");
    await addWorkout(t, "dec2", "2026-12-02T06:00:00Z");

    const { workouts } = await read(t, "list_workouts", {
      from: "2026-12-01T00:00:00-06:00",
      to: "2026-12-02T00:00:00-06:00",
    });
    expect(ids(workouts)).toEqual(["dec1"]);
  });

  test("pages without skipping or repeating a workout", async () => {
    const t = testDb();
    for (const day of [1, 2, 3, 4, 5]) {
      // Hidden workouts in between must not shorten a page.
      await addWorkout(t, `w${day}`, `2026-12-0${day}T12:00:00Z`);
      await addWorkout(t, `x${day}`, `2026-12-0${day}T13:00:00Z`, [], { deletedAt: 5 });
    }
    const seen: string[][] = [];
    let cursor: string | undefined;
    do {
      const page = await read(t, "list_workouts", { limit: 2, cursor });
      seen.push(ids(page.workouts));
      cursor = page.nextCursor ?? undefined;
    } while (cursor !== undefined && seen.length < 5);

    expect(seen.flat()).toEqual(["w5", "w4", "w3", "w2", "w1"]);
    expect(seen[0]).toHaveLength(2);
  });
});

describe("get_workouts", () => {
  const benchSet = { weight: 220.462262185, reps: 5, rpe: 8, notes: " paused " };

  test.each([
    ["pounds", { weightUnit: "lb", weight: 220.46 }],
    ["kilograms", { weightUnit: "kg", weight: 100 }],
  ] as const)("gives weights in the person's unit: %s", async (unit, expected) => {
    const t = testDb();
    await setWeightUnit(t, unit);
    await addWorkout(t, "w1", "2026-12-01T12:00:00Z", [{ sets: [benchSet] }]);

    const { weightUnit, workouts } = await read(t, "get_workouts", { workoutIds: ["w1"] });
    expect(weightUnit).toBe(expected.weightUnit);
    expect(workouts[0].exercises[0].sets).toEqual([
      {
        kind: "working",
        weight: expected.weight,
        reps: 5,
        rpe: 8,
        notes: "paused",
        isCompleted: true,
      },
    ]);
  });

  test("a timed set has a duration and no reps", async () => {
    const t = testDb();
    await addWorkout(t, "w1", "2026-12-01T12:00:00Z", [
      { trackingMethodRaw: "duration", sets: [{ durationSeconds: 45, reps: 8 }] },
    ]);

    const { workouts } = await read(t, "get_workouts", { workoutIds: ["w1"] });
    expect(workouts[0].exercises[0].sets).toEqual([
      { kind: "working", durationSeconds: 45, isCompleted: true },
    ]);
  });

  test("keeps exercises and sets in order and reports ids it can't show", async () => {
    const t = testDb();
    await addWorkout(t, "w1", "2026-12-01T12:00:00Z", [
      { orderIndex: 2, exerciseSnapshotName: "Second", sets: [] },
      { orderIndex: 1, exerciseSnapshotName: "First", sets: [{ reps: 8 }, { reps: 6 }] },
    ]);
    await addWorkout(t, "deleted", "2026-12-02T12:00:00Z", [], { deletedAt: 5 });
    await addWorkout(t, "discarded", "2026-12-02T12:00:00Z", [], { statusRaw: "discarded" });

    const { workouts, notFound } = await read(t, "get_workouts", {
      workoutIds: ["w1", "deleted", "discarded"],
    });
    expect(workouts).toHaveLength(1);
    expect(workouts[0].exercises.map((e: { name: string }) => e.name)).toEqual(["First", "Second"]);
    expect(workouts[0].exercises[0].sets.map((s: { reps: number }) => s.reps)).toEqual([8, 6]);
    expect(notFound).toEqual(["deleted", "discarded"]);
  });

  test("an unusually large result asks for fewer items instead of being cut off", async () => {
    const t = testDb();
    const sets = Array.from({ length: 80 }, () => ({ notes: "x".repeat(2000) }));
    await addWorkout(t, "w1", "2026-12-01T12:00:00Z", [{ sets }, { sets }]);

    const result = await call(t, "get_workouts", { workoutIds: ["w1"] });
    expect(result.isError).toBe(true);
    expect(result.content[0].text).toContain("fewer");
  });
});

describe("get_exercise_history", () => {
  const workoutIds = (page: { workouts: { workoutId: string }[] }) =>
    page.workouts.map(({ workoutId }) => workoutId);

  test("gives completed sets of that exercise only, newest first", async () => {
    const t = testDb();
    await addExercise(t, "bench", { name: "Bench Press" });
    await addWorkout(t, "w1", "2026-12-01T12:00:00Z", [
      { sets: [{ reps: 5 }, { reps: 4, isCompleted: false }] },
      { exerciseClientId: "squat", sets: [{ reps: 10 }] },
    ]);
    await addWorkout(t, "w2", "2026-12-02T12:00:00Z", [{ notes: "easy", sets: [{ reps: 6 }] }]);
    await addWorkout(t, "planned", "2026-12-03T12:00:00Z", [{ sets: [{ isCompleted: false }] }]);
    await addWorkout(t, "gone", "2026-12-04T12:00:00Z", [{ sets: [{}] }], { deletedAt: 5 });

    const history = await read(t, "get_exercise_history", { exerciseId: "bench" });
    expect(history).toMatchObject({
      exercise: { id: "bench", name: "Bench Press" },
      weightUnit: "lb",
      isTruncated: false,
      nextCursor: null,
    });
    expect(workoutIds(history)).toEqual(["w2", "w1"]);
    expect(history.workouts[0].entries).toEqual([
      { notes: "easy", sets: [{ kind: "working", reps: 6 }] },
    ]);
    expect(history.workouts[1].entries).toEqual([{ sets: [{ kind: "working", reps: 5 }] }]);
  });

  test("filters by date and pages past workouts with nothing completed", async () => {
    const t = testDb();
    await addExercise(t, "bench");
    for (const day of [1, 2, 3, 4]) {
      await addWorkout(t, `w${day}`, `2026-12-0${day}T12:00:00Z`, [
        { sets: [{ isCompleted: day !== 3 }] },
      ]);
    }
    const args = { exerciseId: "bench", from: "2026-12-02T00:00:00Z" };
    const first = await read(t, "get_exercise_history", { ...args, limit: 1 });
    const second = await read(t, "get_exercise_history", {
      ...args,
      limit: 1,
      cursor: first.nextCursor,
    });

    expect(workoutIds(first)).toEqual(["w4"]);
    expect(workoutIds(second)).toEqual(["w2"]);
    expect(second.nextCursor).toBeNull();
  });

  test("counts unlinked sets with the same name and equipment unless two exercises could claim them", async () => {
    const t = testDb();
    await addExercise(t, "bench", { name: "Bench press" });
    await addWorkout(t, "same", "2026-12-01T12:00:00Z", [{ exerciseClientId: null, sets: [{}] }]);
    await addWorkout(t, "dumbbell", "2026-12-02T12:00:00Z", [
      { exerciseClientId: null, exerciseSnapshotEquipmentRaw: "dumbbell", sets: [{}] },
    ]);

    const history = () => read(t, "get_exercise_history", { exerciseId: "bench" });
    expect(workoutIds(await history())).toEqual(["same"]);

    await addExercise(t, "bench2", { name: "Bench Press" });
    expect(workoutIds(await history())).toEqual([]);
  });

  test("works for an archived exercise and explains an unknown one", async () => {
    const t = testDb();
    await addExercise(t, "bench", { isArchived: true });
    await addWorkout(t, "w1", "2026-12-01T12:00:00Z", [{ sets: [{}] }]);

    expect(workoutIds(await read(t, "get_exercise_history", { exerciseId: "bench" }))).toEqual([
      "w1",
    ]);
    const unknown = await call(t, "get_exercise_history", { exerciseId: "nope" });
    expect(unknown.isError).toBe(true);
    expect(unknown.content[0].text).toContain("list_exercises");
  });
});

describe("list_templates", () => {
  test("lists exercises in order, using the library's current name when there is one", async () => {
    const t = testDb();
    await addExercise(t, "bench", { name: "Renamed Bench" });
    await addExercise(t, "gone", { deletedAt: 5 });
    await addTemplate(t, "Push", ["gone", "bench", null]);
    await addTemplate(t, "Legs", []);

    const { templates } = await read(t, "list_templates");
    const saved = {
      exerciseId: null,
      name: "Saved Name",
      equipment: "Smith Machine",
      muscleGroup: "Upper Back",
    };
    expect(templates).toEqual([
      { id: "Legs", name: "Legs", exercises: [] },
      {
        id: "Push",
        name: "Push",
        exercises: [
          saved,
          expect.objectContaining({ exerciseId: "bench", name: "Renamed Bench" }),
          saved,
        ],
      },
    ]);
  });
});
