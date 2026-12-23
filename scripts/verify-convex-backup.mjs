// Checks that a Convex export ZIP is a usable backup of Baros before it counts as one.
//
//   node scripts/verify-convex-backup.mjs <snapshot.zip>
//
// Prints table names only. The repo is public, so its workflow logs are too: never print rows,
// row counts, or sizes from here.

import { execFileSync } from "node:child_process";
import { pathToFileURL } from "node:url";

// Production always has rows here. An export where one is empty came from the wrong deployment, or
// from one that has already lost its data.
export const tablesThatNeedRows = ["workoutSessions", "loggedExercises", "loggedSets"];

/** Every problem that makes the ZIP at `path` unusable. An empty list means it passed. */
export function backupProblems(path, schemaTables) {
  try {
    execFileSync("unzip", ["-tqq", path], { stdio: "ignore" });
  } catch {
    return ["The ZIP is missing, incomplete, or corrupt."];
  }

  const sizes = new Map();
  const listing = execFileSync("unzip", ["-l", path], { encoding: "utf8", maxBuffer: 64 * 1024 * 1024 });
  for (const line of listing.split("\n")) {
    const entry = line.match(/^\s*(\d+)\s+\S+\s+\d\d:\d\d\s+(.+)$/);
    if (entry) sizes.set(entry[2], Number(entry[1]));
  }

  const problems = [];
  for (const table of schemaTables) {
    const size = sizes.get(`${table}/documents.jsonl`);
    if (size === undefined) problems.push(`${table} is missing.`);
    else if (size === 0 && tablesThatNeedRows.includes(table)) problems.push(`${table} is empty.`);
  }
  return problems;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const path = process.argv[2];
  if (!path) {
    console.error("Usage: node scripts/verify-convex-backup.mjs <snapshot.zip>");
    process.exit(2);
  }
  // Loaded here so the tests need neither Convex's packages nor a Node that runs TypeScript.
  const { default: schema } = await import("../convex/schema.ts");
  const tables = Object.keys(schema.tables);
  const problems = backupProblems(path, tables);
  for (const problem of problems) console.error(`::error::Convex backup: ${problem}`);
  if (problems.length > 0) process.exit(1);
  console.log(`The backup holds every table in the schema: ${tables.join(", ")}.`);
}
