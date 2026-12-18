import assert from "node:assert/strict";
import { test } from "node:test";
import { resolveSets } from "../src/components/workoutSets.js";

const blank = { weight: "", reps: "" };

test("today’s edits suggest and complete each field independently, even beyond History", () => {
  const sets = resolveSets([
    { weight: "205", reps: "5" },
    { weight: "205", reps: "5" },
    { weight: "215", reps: "6" },
    { weight: "", reps: "7" },
    blank,
  ]);
  assert.deepEqual(sets[3].suggestions, { weight: "215", reps: "6" });
  assert.deepEqual(sets[3].completed, { weight: "215", reps: "7" });
  assert.deepEqual(sets[4].completed, { weight: "215", reps: "7" });
});

test("history is a completion fallback, never a source for later suggestions", () => {
  const sets = resolveSets([blank, blank, blank, blank, blank]);
  assert.deepEqual(sets[0].completed, { weight: "205", reps: "5" });
  assert.deepEqual(sets[1].suggestions, blank);
  assert.deepEqual(sets[4].completed, blank);
});

test("zero weight carries forward and a rejected entry does not claim a fallback", () => {
  const sets = resolveSets([{ weight: "0", reps: "8" }, { weight: "10001", reps: "0" }, blank]);
  assert.deepEqual(sets[1].completed, blank);
  assert.deepEqual(sets[2].suggestions, { weight: "0", reps: "8" });
});
