import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";

import { backupProblems, tablesThatNeedRows } from "./verify-convex-backup.mjs";

const schemaTables = ["userSettings", ...tablesThatNeedRows];
const healthy = Object.fromEntries(schemaTables.map((table) => [table, '{"_id":"1"}\n']));

function problemsFor(tables, damage = (path) => path) {
  const directory = mkdtempSync(join(tmpdir(), "convex-backup-"));
  try {
    for (const [table, rows] of Object.entries(tables)) {
      mkdirSync(join(directory, table));
      writeFileSync(join(directory, table, "documents.jsonl"), rows);
    }
    const path = join(directory, "snapshot.zip");
    execFileSync("zip", ["-qr", path, ...Object.keys(tables)], { cwd: directory });
    return backupProblems(damage(path), schemaTables);
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
}

test("a complete backup passes, and a table that can be empty may be", () => {
  assert.deepEqual(problemsFor(healthy), []);
  assert.deepEqual(problemsFor({ ...healthy, userSettings: "" }), []);
});

test("a backup without a schema table, or with no workouts in it, fails", () => {
  const { userSettings: _, ...withoutSettings } = healthy;
  assert.deepEqual(problemsFor(withoutSettings), ["userSettings is missing."]);
  assert.deepEqual(problemsFor({ ...healthy, loggedSets: "" }), ["loggedSets is empty."]);
});

test("a cut-off or missing download fails", () => {
  const unusable = ["The ZIP is missing, incomplete, or corrupt."];
  assert.deepEqual(
    problemsFor(healthy, (path) => {
      writeFileSync(path, readFileSync(path).subarray(0, 200));
      return path;
    }),
    unusable,
  );
  assert.deepEqual(problemsFor(healthy, (path) => `${path}.absent`), unusable);
});
