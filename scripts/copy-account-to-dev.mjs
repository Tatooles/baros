// Makes one dev account match one production account, so dev has real history to test on.
//
//   node scripts/copy-account-to-dev.mjs            shows what would change
//   node scripts/copy-account-to-dev.mjs --apply    changes it
//
// README → "Copy your account to dev" has the setup. Production is only read, through Convex's
// read-only inline queries. Dev is written through sync:uploadBatch, as if the dev account's own
// phone had made the changes, so signed-in devices download them like any other sync.

import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { parseArgs, promisify } from "node:util";

const production = { deployment: "sensible-reindeer-16", issuer: "https://clerk.baros.fit" };
const dev = { deployment: "glad-cow-603", issuer: "https://glad-krill-22.clerk.accounts.dev" };

// Parents first: the server rejects a child whose parent it doesn't have.
export const tables = [
  "userSettings",
  "exercises",
  "workoutSessions",
  "loggedExercises",
  "loggedSets",
  "workoutTemplates",
];

const serverFields = [
  "_id",
  "_creationTime",
  "ownerTokenIdentifier",
  "serverUpdatedAt",
  "syncOrder",
  "layoutSyncOrder",
  "publishedVersions",
];
// What the app and server take a missing field to mean. An upload that omits one keeps dev's value,
// so the copy always sends them.
const defaults = {
  exercises: { primaryMuscleGroupRaw: "other", trackingMethodRaw: "reps" },
  loggedExercises: {
    exerciseSnapshotEquipmentRaw: "other",
    exerciseSnapshotPrimaryMuscleGroupRaw: "other",
    hasSnapshotMetadata: false,
    supersetGroupID: null,
    trackingMethodRaw: "reps",
  },
  loggedSets: { durationSeconds: null },
};
const versionFields = ["createdAt", "updatedAt", "deletedAt", "baseUpdatedAt"];

// A deleted record can never come back under the same id, so a record deleted in dev is copied
// again under its next id.
export function copyId(clientId, generation) {
  const hex = createHash("sha256").update(`${clientId}:${generation}`).digest("hex");
  return [hex.slice(0, 8), hex.slice(8, 12), `8${hex.slice(13, 16)}`, `8${hex.slice(17, 20)}`, hex.slice(20, 32)].join("-");
}

const isLive = (row) => row.deletedAt === null;
const canonical = (value) =>
  JSON.stringify(value, (_, inner) =>
    inner !== null && typeof inner === "object" && !Array.isArray(inner)
      ? Object.fromEntries(Object.entries(inner).sort(([a], [b]) => (a < b ? -1 : 1)))
      : inner,
  );

function withoutFields(row, names) {
  return Object.fromEntries(Object.entries(row).filter(([name]) => !names.includes(name)));
}

function withDefaults(account) {
  return Object.fromEntries(
    tables.map((table) => [table, account[table].map((row) => ({ ...defaults[table], ...row }))]),
  );
}

// The uploads that make the target match the source. Both hold every row of one account, by table.
export function planCopy(sourceRows, targetRows, nowSeconds) {
  const source = withDefaults(sourceRows);
  const target = withDefaults(targetRows);
  const targetById = Object.fromEntries(
    tables.map((table) => [table, new Map(target[table].map((row) => [row.clientId, row]))]),
  );

  const sessions = source.workoutSessions.filter(isLive);
  const sessionIds = new Set(sessions.map((row) => row.clientId));
  const loggedExercises = source.loggedExercises.filter((row) => isLive(row) && sessionIds.has(row.sessionClientId));
  const loggedExerciseIds = new Set(loggedExercises.map((row) => row.clientId));
  const templates = source.workoutTemplates.filter(isLive);
  // History keeps its link to an exercise deleted from the library, so those come along, deleted.
  const usedExerciseIds = new Set([
    ...loggedExercises.map((row) => row.exerciseClientId),
    ...templates.flatMap((row) => row.entries.map((entry) => entry.exerciseClientId)),
  ]);
  const rows = {
    userSettings: source.userSettings.filter(isLive).slice(0, 1),
    exercises: source.exercises.filter((row) => isLive(row) || (row.createdAt !== 0 && usedExerciseIds.has(row.clientId))),
    workoutSessions: sessions,
    loggedExercises,
    loggedSets: source.loggedSets.filter((row) => isLive(row) && loggedExerciseIds.has(row.loggedExerciseClientId)),
    workoutTemplates: templates,
  };

  const ids = Object.fromEntries(tables.map((table) => [table, new Map()]));
  for (const table of tables) {
    const claimed = new Set();
    const unmatched = [];
    for (const row of rows[table]) {
      let generation = 0;
      while (isLive(row) && targetById[table].get(copyId(row.clientId, generation))?.deletedAt != null) generation += 1;
      while (!isLive(row) && targetById[table].has(copyId(row.clientId, generation + 1))) generation += 1;
      const id = copyId(row.clientId, generation);
      ids[table].set(row.clientId, id);
      if (targetById[table].has(id)) claimed.add(id);
      else if (isLive(row)) unmatched.push(row);
    }
    // The app expects one settings record, and one of each built-in exercise, so the copy takes
    // over the account's own.
    for (const row of unmatched.sort((a, b) => a.createdAt - b.createdAt)) {
      const own = target[table].find(
        (candidate) =>
          isLive(candidate) &&
          !claimed.has(candidate.clientId) &&
          (table === "userSettings" ||
            (table === "exercises" && row.seedIdentifier !== null && candidate.seedIdentifier === row.seedIdentifier)),
      );
      if (own === undefined) continue;
      claimed.add(own.clientId);
      ids[table].set(row.clientId, own.clientId);
    }
  }

  const link = (table, clientId) => ids[table].get(clientId) ?? null;
  const relink = {
    userSettings: () => ({}),
    exercises: () => ({}),
    workoutSessions: (row) => ({
      sourceSessionID: link("workoutSessions", row.sourceSessionID),
      sourceTemplateID: link("workoutTemplates", row.sourceTemplateID),
      healthLinkID: null,
    }),
    loggedExercises: (row) => ({
      sessionClientId: link("workoutSessions", row.sessionClientId),
      exerciseClientId: link("exercises", row.exerciseClientId),
      sourceLoggedExerciseID: link("loggedExercises", row.sourceLoggedExerciseID),
    }),
    loggedSets: (row) => ({
      loggedExerciseClientId: link("loggedExercises", row.loggedExerciseClientId),
      sourceLoggedSetID: link("loggedSets", row.sourceLoggedSetID),
      healthLinkID: null,
    }),
    workoutTemplates: (row) => ({
      entries: row.entries.map((entry) => ({ ...entry, exerciseClientId: link("exercises", entry.exerciseClientId) })),
    }),
  };

  const entries = [];
  const counts = Object.fromEntries(tables.map((table) => [table, { add: 0, change: 0, delete: 0, same: 0 }]));
  const wanted = Object.fromEntries(tables.map((table) => [table, new Set()]));
  for (const table of tables) {
    for (const row of rows[table]) {
      const clientId = ids[table].get(row.clientId);
      const existing = targetById[table].get(clientId);
      const record = { ...withoutFields(row, serverFields), ...relink[table](row), clientId };
      if (isLive(row)) wanted[table].add(clientId);
      if (existing === undefined) {
        counts[table].add += 1;
        entries.push({ kind: table, record: { ...record, baseUpdatedAt: null } });
        continue;
      }
      const differs = Object.entries(withoutFields(record, versionFields)).some(
        ([name, value]) => canonical(value ?? null) !== canonical(existing[name] ?? null),
      );
      if (!isLive(row) || !differs) {
        counts[table].same += 1;
        continue;
      }
      counts[table].change += 1;
      entries.push({
        kind: table,
        record: {
          ...record,
          createdAt: existing.createdAt,
          updatedAt: Math.max(nowSeconds, existing.updatedAt + 0.001),
          baseUpdatedAt: existing.updatedAt,
        },
      });
    }
  }

  // The server deletes everything under a deleted parent, so only the parent needs an entry.
  const parents = {
    loggedExercises: ["workoutSessions", "sessionClientId"],
    loggedSets: ["loggedExercises", "loggedExerciseClientId"],
  };
  const deleted = Object.fromEntries(tables.map((table) => [table, new Set()]));
  for (const table of tables.filter((name) => name !== "userSettings")) {
    for (const row of target[table]) {
      if (!isLive(row) || wanted[table].has(row.clientId)) continue;
      counts[table].delete += 1;
      deleted[table].add(row.clientId);
      const parent = parents[table];
      if (parent !== undefined && deleted[parent[0]].has(row[parent[1]])) continue;
      entries.push({ kind: "tombstone", entityKind: table, clientId: row.clientId, deletedAt: nowSeconds });
    }
  }
  return { entries, counts };
}

const run = promisify(execFile);

async function convex(...args) {
  const env = Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith("CONVEX")));
  const { stdout } = await run("pnpm", ["exec", "convex", "run", ...args], { env, maxBuffer: 256 * 1024 * 1024 });
  return JSON.parse(stdout);
}

async function readAccount({ deployment, issuer }, userId) {
  const owner = JSON.stringify(`${issuer}|${userId}`);
  const pageSize = 2000;
  const account = {};
  for (const table of tables) {
    account[table] = [];
    let page;
    do {
      const cursor = account[table].at(-1)?.serverUpdatedAt ?? -1;
      page = await convex(
        "--deployment",
        deployment,
        "--inline-query",
        `return await ctx.db.query("${table}").withIndex("by_ownerTokenIdentifier_and_serverUpdatedAt",
          (q) => q.eq("ownerTokenIdentifier", ${owner}).gt("serverUpdatedAt", ${cursor})).take(${pageSize});`,
      );
      account[table].push(...page);
    } while (page.length === pageSize);
  }
  return account;
}

async function uploadToDev(userId, entries) {
  const identity = JSON.stringify({ issuer: dev.issuer, subject: userId });
  let next = 0;
  while (next < entries.length) {
    const { results } = await convex(
      "--deployment",
      dev.deployment,
      "--identity",
      identity,
      "sync:uploadBatch",
      JSON.stringify({ entries: entries.slice(next, next + 200) }),
    );
    const rejected = results.find((result) => result.status === "rejected");
    if (rejected !== undefined) throw new Error(`Dev rejected a record: ${rejected.message}`);
    if (results.length === 0) throw new Error("Dev applied nothing.");
    next += results.length;
    console.log(`Uploaded ${next} of ${entries.length}`);
  }
}

async function main() {
  const { values: args } = parseArgs({ options: { apply: { type: "boolean", default: false } } });
  const folder = join(homedir(), ".config", "baros");
  const { productionUserId, devUserId } = JSON.parse(readFileSync(join(folder, "copy-account.json"), "utf8"));
  if (!/^user_\w+$/.test(productionUserId) || !/^user_\w+$/.test(devUserId)) {
    throw new Error("copy-account.json needs productionUserId and devUserId.");
  }

  const source = await readAccount(production, productionUserId);
  if (!source.workoutSessions.some(isLive)) throw new Error("The production account has no workouts.");
  const target = await readAccount(dev, devUserId);
  const plan = planCopy(source, target, Date.now() / 1000);
  console.table(plan.counts);
  if (!args.apply) {
    console.log("Nothing changed. Add --apply to copy.");
    return;
  }
  if (plan.entries.length === 0) return;

  const backups = join(folder, "dev-backups");
  mkdirSync(backups, { recursive: true, mode: 0o700 });
  const backup = join(backups, `${new Date().toISOString().replaceAll(":", "-")}.json`);
  writeFileSync(backup, JSON.stringify(target), { mode: 0o600 });
  console.log(`Saved the dev account as it was: ${backup}`);

  await uploadToDev(devUserId, plan.entries);
  const left = planCopy(source, await readAccount(dev, devUserId), Date.now() / 1000).entries.length;
  if (left > 0) throw new Error(`${left} records still differ. Run it again.`);
  console.log("The dev account matches production.");
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? "").href) await main();
