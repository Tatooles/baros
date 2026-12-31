import assert from "node:assert/strict";
import { test } from "node:test";

import { planCopy, tables } from "./copy-account-to-dev.mjs";

const times = { createdAt: 1, updatedAt: 2, deletedAt: null, serverUpdatedAt: 3 };

function account(rows) {
  return Object.fromEntries(
    tables.map((table) => [table, (rows[table] ?? []).map((row) => ({ ...times, ...row }))]),
  );
}

function production() {
  return account({
    userSettings: [{ clientId: "settings", weightUnitRaw: "kilograms" }],
    exercises: [
      { clientId: "bench", seedIdentifier: "bench-press", name: "Bench Press" },
      { clientId: "belt-squat", seedIdentifier: null, name: "Belt Squat" },
      { clientId: "old-row", seedIdentifier: null, name: "Old Row", deletedAt: 9 },
      { clientId: "unused", seedIdentifier: null, name: "Unused", deletedAt: 9 },
    ],
    workoutSessions: [
      { clientId: "monday", title: "Monday", sourceSessionID: null, sourceTemplateID: "push", healthLinkID: "health" },
      { clientId: "friday", title: "Friday", sourceSessionID: "monday", healthLinkID: null },
      { clientId: "gone", title: "Gone", sourceSessionID: null, healthLinkID: null, deletedAt: 9 },
    ],
    loggedExercises: [
      { clientId: "monday-bench", sessionClientId: "monday", exerciseClientId: "bench" },
      { clientId: "friday-row", sessionClientId: "friday", exerciseClientId: "old-row" },
      { clientId: "orphan", sessionClientId: "gone", exerciseClientId: "bench" },
    ],
    loggedSets: [
      { clientId: "set-1", loggedExerciseClientId: "monday-bench", weight: 100, healthLinkID: null },
      { clientId: "orphan-set", loggedExerciseClientId: "orphan", weight: 1, healthLinkID: null },
    ],
    workoutTemplates: [{ clientId: "push", name: "Push", entries: [{ id: "entry", exerciseClientId: "belt-squat" }] }],
  });
}

function devAccount() {
  return account({
    userSettings: [{ clientId: "dev-settings", weightUnitRaw: "pounds" }],
    exercises: [
      { clientId: "dev-bench", seedIdentifier: "bench-press", name: "Bench Press" },
      { clientId: "dev-junk", seedIdentifier: null, name: "ghjkj" },
    ],
    workoutSessions: [{ clientId: "dev-workout", title: "Test" }],
    loggedExercises: [{ clientId: "dev-logged", sessionClientId: "dev-workout", exerciseClientId: "dev-bench" }],
  });
}

function applyPlan(target, { entries }) {
  const result = structuredClone(target);
  const remove = (table, clientId, deletedAt) => {
    result[table].find((row) => row.clientId === clientId).deletedAt = deletedAt;
    const child = { workoutSessions: ["loggedExercises", "sessionClientId"], loggedExercises: ["loggedSets", "loggedExerciseClientId"] }[table];
    if (child === undefined) return;
    for (const row of result[child[0]]) {
      if (row[child[1]] === clientId && row.deletedAt === null) remove(child[0], row.clientId, deletedAt);
    }
  };
  for (const entry of entries) {
    if (entry.kind === "tombstone") {
      remove(entry.entityKind, entry.clientId, entry.deletedAt);
      continue;
    }
    const { baseUpdatedAt, ...record } = entry.record;
    const existing = result[entry.kind].find((row) => row.clientId === record.clientId);
    if (existing === undefined) {
      assert.equal(baseUpdatedAt, null);
      result[entry.kind].push({ ...record, serverUpdatedAt: 4 });
    } else {
      assert.equal(baseUpdatedAt, existing.updatedAt);
      Object.assign(existing, record);
    }
  }
  return result;
}

const live = (rows) => rows.filter((row) => row.deletedAt === null);
const copied = () => applyPlan(devAccount(), planCopy(production(), devAccount(), 100));

test("dev ends up with production's live records, linked to each other", () => {
  const result = copied();
  assert.deepEqual(live(result.workoutSessions).map((row) => row.title), ["Monday", "Friday"]);
  assert.deepEqual(live(result.exercises).map((row) => row.name), ["Bench Press", "Belt Squat"]);
  assert.equal(live(result.loggedExercises).length, 2);
  assert.deepEqual(live(result.loggedSets).map((row) => row.weight), [100]);

  const [monday, friday] = live(result.workoutSessions);
  const [mondayBench, fridayRow] = live(result.loggedExercises);
  assert.equal(mondayBench.sessionClientId, monday.clientId);
  assert.equal(live(result.loggedSets)[0].loggedExerciseClientId, mondayBench.clientId);
  assert.equal(friday.sourceSessionID, monday.clientId);
  assert.equal(monday.sourceTemplateID, live(result.workoutTemplates)[0].clientId);
  assert.equal(monday.healthLinkID, null);
  const beltSquat = live(result.exercises).find((row) => row.name === "Belt Squat");
  assert.equal(live(result.workoutTemplates)[0].entries[0].exerciseClientId, beltSquat.clientId);
  const oldRow = result.exercises.find((row) => row.clientId === fridayRow.exerciseClientId);
  assert.deepEqual([oldRow.name, oldRow.deletedAt], ["Old Row", 9]);
});

test("the copy takes over dev's settings and built-in exercises", () => {
  const result = copied();
  assert.deepEqual(result.userSettings.map((row) => [row.clientId, row.weightUnitRaw]), [["dev-settings", "kilograms"]]);
  assert.equal(live(result.loggedExercises)[0].exerciseClientId, "dev-bench");
});

test("a second copy has nothing to do", () => {
  assert.deepEqual(planCopy(production(), copied(), 200).entries, []);
});

test("a workout edited or deleted in dev comes back, sets included", () => {
  const dev = copied();
  const [monday, friday] = live(dev.workoutSessions);
  Object.assign(friday, { title: "Edited", updatedAt: 150 });
  const deletion = [{ kind: "tombstone", entityKind: "workoutSessions", clientId: monday.clientId, deletedAt: 150 }];
  const edited = applyPlan(dev, { entries: deletion });
  assert.equal(live(edited.loggedSets).length, 0);

  const result = applyPlan(edited, planCopy(production(), edited, 200));
  assert.deepEqual(live(result.workoutSessions).map((row) => row.title).sort(), ["Friday", "Monday"]);
  assert.equal(live(result.loggedSets).length, 1);
  assert.deepEqual(planCopy(production(), result, 300).entries, []);
});

test("a field production never stored goes back to its default", () => {
  const dev = copied();
  Object.assign(live(dev.exercises)[0], { trackingMethodRaw: "duration", updatedAt: 150 });
  Object.assign(live(dev.loggedSets)[0], { durationSeconds: 60, updatedAt: 150 });
  const result = applyPlan(dev, planCopy(production(), dev, 200));
  assert.equal(live(result.exercises)[0].trackingMethodRaw, "reps");
  assert.equal(live(result.loggedSets)[0].durationSeconds, null);
});

test("what production deleted since the last copy is deleted in dev", () => {
  const source = production();
  for (const row of source.workoutSessions) if (row.clientId === "monday") row.deletedAt = 150;
  for (const row of source.exercises) if (row.clientId === "belt-squat") row.deletedAt = 150;
  const result = applyPlan(copied(), planCopy(source, copied(), 200));
  assert.deepEqual(live(result.workoutSessions).map((row) => row.title), ["Friday"]);
  assert.deepEqual(live(result.exercises).map((row) => row.name), ["Bench Press"]);
  assert.deepEqual(planCopy(source, result, 300).entries, []);
});
