// Repairs an export of production from a nightly backup, without contacting Convex. README →
// "Restore everything" has the steps around it.
//
//   node scripts/restore-convex-backup.mjs --backup <nightly>.zip --current <before-restore>.zip \
//     --out <restored>.zip [--undo-changes] [--undo-deletions] [--skip-owners <file>]
//
// The result is the current data with the damage undone, ready for `convex import --replace-all`.
// Vanished rows always come back. The two options add the other kinds of damage, for every
// account: convex/syncRestore.plan.ts says exactly what each does. The file for --skip-owners has
// one account id per line.

import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { documentLine, planRestore } from "../convex/syncRestore.plan.ts";
import { backupProblems } from "./verify-convex-backup.mjs";

const { values: args } = parseArgs({
  options: {
    backup: { type: "string" },
    current: { type: "string" },
    out: { type: "string" },
    "undo-changes": { type: "boolean", default: false },
    "undo-deletions": { type: "boolean", default: false },
    "skip-owners": { type: "string" },
  },
});

function fail(message) {
  console.error(message);
  process.exit(1);
}

if (!args.backup || !args.current || !args.out) fail("Pass --backup, --current, and --out.");
const out = resolve(args.out);
if (existsSync(out)) fail(`${out} already exists.`);

const { default: schema } = await import("../convex/schema.ts");
const tableNames = Object.keys(schema.tables);
const problems = backupProblems(args.backup, tableNames);
if (problems.length > 0) fail(`The backup isn't usable: ${problems.join(" ")}`);

// The unpacked rows are users' data, so they stay next to the result and are removed at the end.
const work = mkdtempSync(join(dirname(out), ".restore-"));
try {
  const readTables = (zip, name) => {
    const folder = join(work, name);
    execFileSync("unzip", ["-q", resolve(zip), "-d", folder]);
    return Object.fromEntries(
      tableNames.map((table) => {
        const lines = readFileSync(join(folder, table, "documents.jsonl"), "utf8").split("\n");
        return [table, lines.filter(Boolean).map((line) => JSON.parse(line))];
      }),
    );
  };
  const current = readTables(args.current, "current");
  const plan = planRestore(readTables(args.backup, "backup"), current, {
    undoChanges: args["undo-changes"],
    undoDeletions: args["undo-deletions"],
    skipOwners: args["skip-owners"]
      ? readFileSync(args["skip-owners"], "utf8").split("\n").map((line) => line.trim()).filter(Boolean)
      : [],
    nowMs: Date.now(),
    newId: randomUUID,
  });

  for (const table of tableNames) {
    writeFileSync(join(work, "current", table, "documents.jsonl"), plan.tables[table].map(documentLine).join(""));
  }
  execFileSync("zip", ["-q", "-r", "-X", out, "."], { cwd: join(work, "current") });

  console.log("Differences from the backup:");
  console.table(plan.found);
  console.log("Vanished rows: put back.");
  console.log(`Changed rows: ${args["undo-changes"] ? "rolled back" : "left as they are now (--undo-changes rolls them back)"}.`);
  console.log(`Deleted rows: ${args["undo-deletions"] ? "brought back" : "left deleted (--undo-deletions brings them back)"}.`);
  if (plan.clearedExerciseLinks > 0) {
    console.log(`Logged exercises whose library exercise is in neither file, kept by name only: ${plan.clearedExerciseLinks}.`);
  }
  if (plan.ownersWithNothingLeft.length > 0) {
    writeFileSync(`${out}.owners.txt`, `${plan.ownersWithNothingLeft.join("\n")}\n`, { mode: 0o600 });
    console.log(`\nAccounts with data in the backup and none now, put back: ${plan.ownersWithNothingLeft.length}.`);
    console.log(`Check each one in Clerk. If any were deleted, run this again with --skip-owners and their ids: ${out}.owners.txt`);
  }
  console.log(`\nWrote ${out}`);
} finally {
  rmSync(work, { recursive: true, force: true });
}
