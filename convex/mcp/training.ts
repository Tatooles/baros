import { paginationOptsValidator } from "convex/server";
import { v } from "convex/values";
import type { Doc } from "../_generated/dataModel";
import { internalQuery, type QueryCtx } from "../_generated/server";
import { accountDeletionBlocksOwner } from "../sync";

// What a Connected Assistant can read. Every query takes the owner the token was
// verified for, returns null while that account is being deleted, and shows what
// the app shows: nothing deleted, no discarded workouts, weights in the person's
// unit. It returns raw sets; estimates and records are computed only in the app.

const maxLibraryRows = 2000;
// Deleted rows count toward these two, so they sit far above any real workout.
const maxExercisesPerWorkout = 500;
const maxSetsPerExercise = 500;
const maxHistoryRows = 1000;
const maxLoggedRows = 10_000;
const maxClaimReads = 2000;
const maxNotesLength = 1000;

const owner = { ownerTokenIdentifier: v.string() };
// The phone's dates sync as epoch seconds (SyncPayloads.swift), unlike the
// milliseconds of server times such as serverUpdatedAt.
const startedAtRange = {
  from: v.optional(v.number()), // inclusive, epoch seconds
  to: v.optional(v.number()), // exclusive, epoch seconds
};
/** Set by any read that hits its cap, so no result passes for complete when it isn't. */
type ReadStatus = { isTruncated: boolean };

const offsetPage = { offset: v.number(), limit: v.number() };

export const exercises = internalQuery({
  args: {
    ...owner,
    ...offsetPage,
    search: v.optional(v.string()),
    includeArchived: v.boolean(),
  },
  handler: async (ctx, args) => {
    if (await accountDeletionBlocksOwner(ctx, args.ownerTokenIdentifier)) {
      return null;
    }
    const rows = await ctx.db
      .query("exercises")
      .withIndex("by_ownerTokenIdentifier_and_serverUpdatedAt", (q) =>
        q.eq("ownerTokenIdentifier", args.ownerTokenIdentifier),
      )
      .order("desc")
      .take(maxLibraryRows);
    const matching = rows
      .filter((row) => row.deletedAt === null && (args.includeArchived || !row.isArchived))
      .map((row) => ({
        id: row.clientId,
        name: row.name,
        ...libraryMetadata(row),
        tracks: trackingMethod(row),
        isArchived: row.isArchived,
      }))
      .filter((exercise) => matchesSearch(exercise, args.search ?? ""))
      .sort((a, b) => a.name.localeCompare(b.name) || a.id.localeCompare(b.id));
    const end = args.offset + args.limit;
    return {
      exercises: matching.slice(args.offset, end),
      nextOffset: end < matching.length ? end : null,
      isTruncated: rows.length === maxLibraryRows,
    };
  },
});

export const workouts = internalQuery({
  args: { ...owner, ...startedAtRange, paginationOpts: paginationOptsValidator },
  handler: async (ctx, { ownerTokenIdentifier, from, to, paginationOpts }) => {
    if (await accountDeletionBlocksOwner(ctx, ownerTokenIdentifier)) {
      return null;
    }
    const page = await ctx.db
      .query("workoutSessions")
      .withIndex("by_owner_and_statusRaw_and_deletedAt_and_startedAt", (q) =>
        q
          .eq("ownerTokenIdentifier", ownerTokenIdentifier)
          .eq("statusRaw", "completed")
          .eq("deletedAt", null)
          .gte("startedAt", from ?? -Infinity)
          .lt("startedAt", to ?? Infinity),
      )
      .order("desc")
      .paginate(paginationOpts);
    const status: ReadStatus = { isTruncated: false };
    const workouts = await Promise.all(
      page.page.map(async (session) => ({
        ...workoutHeading(session),
        exercises: await Promise.all(
          (await loggedExercisesIn(ctx, session, status)).map(async (row) => ({
            ...(await loggedExerciseHeading(ctx, row)),
            completedSets: (await setsIn(ctx, row, status)).filter((set) => set.isCompleted)
              .length,
          })),
        ),
      })),
    );
    return {
      workouts,
      isTruncated: status.isTruncated,
      nextCursor: page.isDone ? null : page.continueCursor,
    };
  },
});

export const workoutDetails = internalQuery({
  args: { ...owner, workoutIds: v.array(v.string()) },
  handler: async (ctx, { ownerTokenIdentifier, workoutIds }) => {
    if (await accountDeletionBlocksOwner(ctx, ownerTokenIdentifier)) {
      return null;
    }
    const unit = await weightUnit(ctx, ownerTokenIdentifier);
    const status: ReadStatus = { isTruncated: false };
    const found = await Promise.all(
      [...new Set(workoutIds)].map(async (id) => {
        const session = await visibleSession(ctx, ownerTokenIdentifier, id);
        if (session === null) {
          return { id, workout: null };
        }
        const rows = await loggedExercisesIn(ctx, session, status);
        const workout = {
          ...workoutHeading(session),
          ...notesOf(session),
          exercises: await Promise.all(
            rows.map(async (row) => ({
              ...(await loggedExerciseHeading(ctx, row)),
              ...notesOf(row),
              sets: (await setsIn(ctx, row, status)).map((set) => ({
                ...setValues(set, row, unit),
                isCompleted: set.isCompleted,
              })),
            })),
          ),
        };
        return { id, workout };
      }),
    );
    return {
      weightUnit: unit,
      workouts: found.flatMap(({ workout }) => (workout === null ? [] : [workout])),
      isTruncated: status.isTruncated,
      notFound: found.flatMap(({ id, workout }) => (workout === null ? [id] : [])),
    };
  },
});

export const exerciseHistory = internalQuery({
  args: { ...owner, ...startedAtRange, ...offsetPage, exerciseId: v.string() },
  handler: async (ctx, args) => {
    const { ownerTokenIdentifier, exerciseId } = args;
    if (await accountDeletionBlocksOwner(ctx, ownerTokenIdentifier)) {
      return null;
    }
    const exercise = await visibleExercise(ctx, ownerTokenIdentifier, exerciseId);
    if (exercise === null) {
      return { found: false as const };
    }

    const linked = await rowsLinkedTo(ctx, ownerTokenIdentifier, exerciseId);
    const unlinked = await unlinkedRowsOf(ctx, exercise, linked);
    const rowsBySession = new Map<string, Doc<"loggedExercises">[]>();
    for (const row of [...linked, ...unlinked.rows].filter((row) => row.deletedAt === null)) {
      rowsBySession.set(row.sessionClientId, [
        ...(rowsBySession.get(row.sessionClientId) ?? []),
        row,
      ]);
    }
    const sessions = (
      await Promise.all(
        [...rowsBySession.keys()].map((id) => visibleSession(ctx, ownerTokenIdentifier, id)),
      )
    )
      .filter((session) => session !== null)
      .filter(({ startedAt }) => startedAt >= (args.from ?? -Infinity))
      .filter(({ startedAt }) => startedAt < (args.to ?? Infinity))
      .sort((a, b) => b.startedAt - a.startedAt || a.clientId.localeCompare(b.clientId));

    // Only a workout with a completed set counts as having done the exercise, so
    // keep going until the page is full rather than returning a short one.
    const unit = await weightUnit(ctx, ownerTokenIdentifier);
    const status: ReadStatus = {
      isTruncated: linked.length === maxHistoryRows || unlinked.isTruncated,
    };
    const workouts = [];
    let next = args.offset;
    for (; next < sessions.length && workouts.length < args.limit; next += 1) {
      const session = sessions[next];
      const rows = (rowsBySession.get(session.clientId) ?? []).sort(
        (a, b) => a.orderIndex - b.orderIndex,
      );
      const entries = await Promise.all(
        rows.map(async (row) => ({
          ...notesOf(row),
          sets: (await setsIn(ctx, row, status))
            .filter((set) => set.isCompleted)
            .map((set) => setValues(set, row, unit)),
        })),
      );
      const performed = entries.filter((entry) => entry.sets.length > 0);
      if (performed.length > 0) {
        workouts.push({
          workoutId: session.clientId,
          title: session.title,
          startedAt: isoDate(session.startedAt),
          entries: performed,
        });
      }
    }
    return {
      found: true as const,
      exercise: { id: exercise.clientId, name: exercise.name, ...libraryMetadata(exercise) },
      weightUnit: unit,
      workouts,
      nextOffset: next < sessions.length ? next : null,
      isTruncated: status.isTruncated,
    };
  },
});

export const templates = internalQuery({
  args: { ...owner, ...offsetPage },
  handler: async (ctx, { ownerTokenIdentifier, offset, limit }) => {
    if (await accountDeletionBlocksOwner(ctx, ownerTokenIdentifier)) {
      return null;
    }
    const rows = await ctx.db
      .query("workoutTemplates")
      .withIndex("by_ownerTokenIdentifier_and_serverUpdatedAt", (q) =>
        q.eq("ownerTokenIdentifier", ownerTokenIdentifier),
      )
      .order("desc")
      .take(maxLibraryRows);
    const visible = rows
      .filter((row) => row.deletedAt === null)
      .sort((a, b) => a.name.localeCompare(b.name) || a.clientId.localeCompare(b.clientId));
    const end = offset + limit;
    const page = visible.slice(offset, end);
    return {
      templates: await Promise.all(page.map((template) => templateView(ctx, template))),
      nextOffset: end < visible.length ? end : null,
      isTruncated:
        rows.length === maxLibraryRows ||
        page.some((template) => template.entries.length > maxExercisesPerWorkout),
    };
  },
});

/** A template as the app lists it. */
export async function templateView(ctx: QueryCtx, template: Doc<"workoutTemplates">) {
  return {
    id: template.clientId,
    name: template.name,
    exercises: await Promise.all(
      template.entries.slice(0, maxExercisesPerWorkout).map(async (entry) => {
        const exercise =
          entry.exerciseClientId === null
            ? null
            : await visibleExercise(ctx, template.ownerTokenIdentifier, entry.exerciseClientId);
        // The app shows the library's current name, and the saved one only
        // when the exercise is gone.
        return exercise === null
          ? {
              exerciseId: null,
              name: entry.exerciseSnapshotName,
              equipment: displayName(entry.exerciseSnapshotEquipmentRaw),
              muscleGroup: displayName(entry.exerciseSnapshotPrimaryMuscleGroupRaw),
            }
          : {
              exerciseId: exercise.clientId,
              name: exercise.name,
              ...libraryMetadata(exercise),
            };
      }),
    ),
  };
}

// Rows

async function visibleSession(ctx: QueryCtx, ownerTokenIdentifier: string, clientId: string) {
  const session = await ctx.db
    .query("workoutSessions")
    .withIndex("by_ownerTokenIdentifier_and_clientId", (q) =>
      q.eq("ownerTokenIdentifier", ownerTokenIdentifier).eq("clientId", clientId),
    )
    .first();
  return session?.deletedAt === null && session.statusRaw === "completed" ? session : null;
}

export async function visibleExercise(ctx: QueryCtx, ownerTokenIdentifier: string, clientId: string) {
  const exercise = await ctx.db
    .query("exercises")
    .withIndex("by_ownerTokenIdentifier_and_clientId", (q) =>
      q.eq("ownerTokenIdentifier", ownerTokenIdentifier).eq("clientId", clientId),
    )
    .first();
  return exercise?.deletedAt === null ? exercise : null;
}

async function loggedExercisesIn(
  ctx: QueryCtx,
  session: Doc<"workoutSessions">,
  status: ReadStatus,
) {
  const rows = await ctx.db
    .query("loggedExercises")
    .withIndex("by_ownerTokenIdentifier_and_sessionClientId", (q) =>
      q
        .eq("ownerTokenIdentifier", session.ownerTokenIdentifier)
        .eq("sessionClientId", session.clientId),
    )
    .take(maxExercisesPerWorkout + 1);
  status.isTruncated ||= rows.length > maxExercisesPerWorkout;
  return inOrder(rows.slice(0, maxExercisesPerWorkout));
}

async function setsIn(
  ctx: QueryCtx,
  loggedExercise: Doc<"loggedExercises">,
  status: ReadStatus,
) {
  const rows = await ctx.db
    .query("loggedSets")
    .withIndex("by_ownerTokenIdentifier_and_loggedExerciseClientId", (q) =>
      q
        .eq("ownerTokenIdentifier", loggedExercise.ownerTokenIdentifier)
        .eq("loggedExerciseClientId", loggedExercise.clientId),
    )
    .take(maxSetsPerExercise + 1);
  status.isTruncated ||= rows.length > maxSetsPerExercise;
  return inOrder(rows.slice(0, maxSetsPerExercise));
}

function inOrder<Row extends { deletedAt: number | null; orderIndex: number }>(rows: Row[]) {
  return rows
    .filter((row) => row.deletedAt === null)
    .sort((a, b) => a.orderIndex - b.orderIndex);
}

async function rowsLinkedTo(
  ctx: QueryCtx,
  ownerTokenIdentifier: string,
  exerciseClientId: string | null,
) {
  return await ctx.db
    .query("loggedExercises")
    .withIndex("by_ownerTokenIdentifier_and_exerciseClientId", (q) =>
      q.eq("ownerTokenIdentifier", ownerTokenIdentifier).eq("exerciseClientId", exerciseClientId),
    )
    .order("desc")
    .take(maxHistoryRows);
}

/**
 * Logged exercises that lost their library link but belong to this exercise, by the
 * rule in ExerciseHistorySummary.swift. The name and equipment saved with one say whose
 * it is: the one exercise with linked workouts saved under that name, so a rename keeps
 * its history. An active exercise that has the name now comes first, if it is the only
 * one and no other active exercise has such workouts.
 */
async function unlinkedRowsOf(
  ctx: QueryCtx,
  exercise: Doc<"exercises">,
  linked: Doc<"loggedExercises">[],
) {
  const { ownerTokenIdentifier } = exercise;
  const names = new Set([
    snapshotIdentity(exercise.name, exercise.equipmentRaw),
    ...linked
      .filter((row) => row.deletedAt === null)
      .map((row) => loggedIdentity(row, exercise)),
  ]);
  const unlinked = await rowsLinkedTo(ctx, ownerTokenIdentifier, null);
  const isTruncated = unlinked.length === maxHistoryRows;
  const candidates = unlinked.filter(
    (row) => row.deletedAt === null && names.has(loggedIdentity(row, null)),
  );
  if (candidates.length === 0) {
    return { rows: [], isTruncated };
  }

  // Leave them out rather than guess whose they are.
  const tooMuchToRead = { rows: [], isTruncated: true };
  // Rare enough to read everything: most accounts have no unlinked rows at all.
  const [library, logged] = await Promise.all([
    ctx.db
      .query("exercises")
      .withIndex("by_ownerTokenIdentifier_and_serverUpdatedAt", (q) =>
        q.eq("ownerTokenIdentifier", ownerTokenIdentifier),
      )
      .take(maxLibraryRows + 1),
    ctx.db
      .query("loggedExercises")
      .withIndex("by_ownerTokenIdentifier_and_serverUpdatedAt", (q) =>
        q.eq("ownerTokenIdentifier", ownerTokenIdentifier),
      )
      .take(maxLoggedRows + 1),
  ]);
  if (library.length > maxLibraryRows || logged.length > maxLoggedRows) {
    return tooMuchToRead;
  }

  const exercisesById = new Map(library.map((row) => [row.clientId, row]));
  const active = library.filter((row) => row.deletedAt === null && !row.isArchived);
  const activeIds = new Set(active.map((row) => row.clientId));
  const owned = new Set<string>();
  const budget = { reads: maxClaimReads };
  for (const name of new Set(candidates.map((row) => loggedIdentity(row, null)))) {
    const rowsByExercise = new Map<string, Doc<"loggedExercises">[]>();
    for (const row of logged) {
      const id = row.exerciseClientId;
      if (
        id !== null &&
        row.deletedAt === null &&
        loggedIdentity(row, exercisesById.get(id) ?? null) === name
      ) {
        rowsByExercise.set(id, [...(rowsByExercise.get(id) ?? []), row]);
      }
    }
    const tied: string[] = [];
    for (const [id, rows] of rowsByExercise) {
      const isTied = await anyPerformed(ctx, rows, budget);
      if (isTied === null) {
        return tooMuchToRead;
      }
      if (isTied) {
        tied.push(id);
      }
    }
    const named = active.filter((row) => snapshotIdentity(row.name, row.equipmentRaw) === name);
    const owners =
      named.length === 1 && !tied.some((id) => activeIds.has(id)) ? [named[0].clientId] : tied;
    if (owners.length === 1 && owners[0] === exercise.clientId) {
      owned.add(name);
    }
  }
  return { rows: candidates.filter((row) => owned.has(loggedIdentity(row, null))), isTruncated };
}

/**
 * Whether History shows any of these: a completed set in a completed workout. Null when
 * the budget, shared by every check in a request, runs out before that is known.
 */
async function anyPerformed(
  ctx: QueryCtx,
  rows: Doc<"loggedExercises">[],
  budget: { reads: number },
): Promise<boolean | null> {
  for (const row of rows) {
    budget.reads -= 2; // Two lookups, however little they find.
    if (budget.reads <= 0) {
      return null;
    }
    if ((await visibleSession(ctx, row.ownerTokenIdentifier, row.sessionClientId)) === null) {
      continue;
    }
    const sets = await ctx.db
      .query("loggedSets")
      .withIndex("by_ownerTokenIdentifier_and_loggedExerciseClientId", (q) =>
        q
          .eq("ownerTokenIdentifier", row.ownerTokenIdentifier)
          .eq("loggedExerciseClientId", row.clientId),
      )
      .take(budget.reads);
    if (sets.some((set) => set.deletedAt === null && set.isCompleted)) {
      return true;
    }
    budget.reads -= sets.length;
  }
  return budget.reads > 0 ? false : null;
}

function loggedIdentity(row: Doc<"loggedExercises">, exercise: Doc<"exercises"> | null) {
  const equipmentRaw = snapshotRaw(row, row.exerciseSnapshotEquipmentRaw);
  return snapshotIdentity(row.exerciseSnapshotName, equipmentRaw ?? exercise?.equipmentRaw ?? null);
}

function snapshotIdentity(name: string, equipmentRaw: string | null) {
  return JSON.stringify([name.toLowerCase(), equipmentRaw?.toLowerCase() ?? null]);
}

// Values

type WeightUnit = "lb" | "kg";

async function weightUnit(ctx: QueryCtx, ownerTokenIdentifier: string): Promise<WeightUnit> {
  const rows = await ctx.db
    .query("userSettings")
    .withIndex("by_ownerTokenIdentifier_and_serverUpdatedAt", (q) =>
      q.eq("ownerTokenIdentifier", ownerTokenIdentifier),
    )
    .take(100);
  const [settings] = rows
    .filter((row) => row.deletedAt === null)
    .sort((a, b) => a.createdAt - b.createdAt);
  return settings?.weightUnitRaw === "kilograms" ? "kg" : "lb";
}

/** The app stores every weight in pounds, whichever unit the person uses. */
function displayWeight(pounds: number, unit: WeightUnit) {
  const poundsPerKilogram = 2.20462262185; // MeasurementUnit.swift
  const weight = unit === "kg" ? pounds / poundsPerKilogram : pounds;
  return Math.round(weight * 100) / 100;
}

/** A set as History shows it: time or reps, never both, and only believable numbers. */
function setValues(set: Doc<"loggedSets">, row: Doc<"loggedExercises">, unit: WeightUnit) {
  const weight = inRange(set.weight, 0, 10_000);
  const rpe = inRange(set.rpe, 1, 10);
  const reps = inRange(set.reps, 1, 1000);
  const durationSeconds = inRange(set.durationSeconds, 1, 3599);
  const isTimed = trackingMethod(row) === "duration";
  return {
    kind: set.kindRaw,
    ...(weight === null ? {} : { weight: displayWeight(weight, unit) }),
    ...(isTimed || reps === null ? {} : { reps }),
    ...(!isTimed || durationSeconds === null ? {} : { durationSeconds }),
    ...(rpe === null ? {} : { rpe }),
    ...notesOf(set),
  };
}

// The ranges in WorkoutNumericInputPolicy.swift.
function inRange(value: number | null | undefined, min: number, max: number) {
  return value != null && value >= min && value <= max ? value : null;
}

function workoutHeading(session: Doc<"workoutSessions">) {
  const elapsed = session.endedAt === null ? 0 : session.endedAt - session.startedAt;
  return {
    id: session.clientId,
    title: session.title,
    startedAt: isoDate(session.startedAt),
    durationSeconds: Math.round(
      session.durationSeconds > 0 ? session.durationSeconds : Math.max(0, elapsed),
    ),
  };
}

/** The exercise as it was named when it was logged, which is what History shows. */
async function loggedExerciseHeading(ctx: QueryCtx, row: Doc<"loggedExercises">) {
  const equipmentRaw = snapshotRaw(row, row.exerciseSnapshotEquipmentRaw);
  const muscleGroupRaw = snapshotRaw(row, row.exerciseSnapshotPrimaryMuscleGroupRaw);
  const exercise =
    row.exerciseClientId !== null && (equipmentRaw === null || muscleGroupRaw === null)
      ? await visibleExercise(ctx, row.ownerTokenIdentifier, row.exerciseClientId)
      : null;
  const library = exercise === null ? null : libraryMetadata(exercise);
  return {
    exerciseId: row.exerciseClientId,
    name: row.exerciseSnapshotName,
    equipment: equipmentRaw === null ? (library?.equipment ?? null) : displayName(equipmentRaw),
    muscleGroup:
      muscleGroupRaw === null ? (library?.muscleGroup ?? null) : displayName(muscleGroupRaw),
  };
}

/** Null when an older build logged the exercise without saving this. */
function snapshotRaw(row: Doc<"loggedExercises">, raw: string | undefined) {
  return raw === undefined || (raw === "other" && row.hasSnapshotMetadata !== true) ? null : raw;
}

function libraryMetadata(exercise: Doc<"exercises">) {
  const group = exercise.primaryMuscleGroupRaw ?? "other";
  return {
    equipment: displayName(exercise.equipmentRaw),
    // Older builds saved only the free-text muscle.
    muscleGroup: displayName(
      group === "other" && exercise.primaryMuscleRaw !== "" ? exercise.primaryMuscleRaw : group,
    ),
  };
}

function trackingMethod(row: { trackingMethodRaw?: string }) {
  return row.trackingMethodRaw === "duration" ? "duration" : "reps";
}

/** "smithMachine" as the app writes it: "Smith Machine". */
function displayName(raw: string) {
  const words = raw.replace(/([a-z])([A-Z])/g, "$1 $2");
  return words.charAt(0).toUpperCase() + words.slice(1);
}

/** Every word must appear, so "Romanian deadlifts" finds "Romanian Deadlift". */
function matchesSearch(
  exercise: { name: string; equipment: string; muscleGroup: string },
  search: string,
) {
  const text = `${exercise.name} ${exercise.equipment} ${exercise.muscleGroup}`.toLowerCase();
  return search
    .toLowerCase()
    .split(/\s+/)
    .every((word) => text.includes(word.replace(/s$/, "")));
}

function notesOf({ notes }: { notes: string }) {
  const trimmed = notes.trim();
  if (trimmed === "") {
    return {};
  }
  return {
    notes: trimmed.length > maxNotesLength ? `${trimmed.slice(0, maxNotesLength)}…` : trimmed,
  };
}

function isoDate(epochSeconds: number) {
  return new Date(epochSeconds * 1000).toISOString();
}
