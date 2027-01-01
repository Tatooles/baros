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
    const { rows, isTruncated } = await newestExercises(ctx, args.ownerTokenIdentifier);
    const matching = rows
      .filter((row) => row.deletedAt === null && (args.includeArchived || !row.isArchived))
      .map(exerciseView)
      .filter((exercise) => matchesSearch(exercise, args.search ?? ""))
      .sort((a, b) => a.name.localeCompare(b.name) || a.id.localeCompare(b.id));
    const end = args.offset + args.limit;
    return {
      exercises: matching.slice(args.offset, end),
      nextOffset: end < matching.length ? end : null,
      isTruncated,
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
    const unlinked = await unlinkedRowsNaming(ctx, exercise);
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

/** The library's rows, deleted ones included. */
export async function newestExercises(ctx: QueryCtx, ownerTokenIdentifier: string) {
  const rows = await ctx.db
    .query("exercises")
    .withIndex("by_ownerTokenIdentifier_and_serverUpdatedAt", (q) =>
      q.eq("ownerTokenIdentifier", ownerTokenIdentifier),
    )
    .order("desc")
    .take(maxLibraryRows);
  return { rows, isTruncated: rows.length === maxLibraryRows };
}

/** An exercise as the library lists it. */
export function exerciseView(exercise: Doc<"exercises">) {
  return {
    id: exercise.clientId,
    name: exercise.name,
    ...libraryMetadata(exercise),
    tracks: trackingMethod(exercise),
    isArchived: exercise.isArchived,
  };
}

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
 * Logged exercises with no library link that carry this exercise's name and
 * equipment. As in ExerciseHistorySummary.swift, they count as its history unless
 * another exercise in the library could claim them too.
 */
async function unlinkedRowsNaming(ctx: QueryCtx, exercise: Doc<"exercises">) {
  const unlinked = await rowsLinkedTo(ctx, exercise.ownerTokenIdentifier, null);
  const name = exercise.name.toLowerCase();
  const rows = unlinked.filter(
    (row) =>
      row.exerciseSnapshotName.toLowerCase() === name &&
      snapshotRaw(row, row.exerciseSnapshotEquipmentRaw) === exercise.equipmentRaw,
  );
  if (rows.length > 0) {
    const library = await ctx.db
      .query("exercises")
      .withIndex("by_ownerTokenIdentifier_and_serverUpdatedAt", (q) =>
        q.eq("ownerTokenIdentifier", exercise.ownerTokenIdentifier),
      )
      .take(maxLibraryRows);
    const isShared = library.some(
      (other) =>
        other._id !== exercise._id &&
        other.deletedAt === null &&
        !other.isArchived &&
        other.name.toLowerCase() === name &&
        other.equipmentRaw === exercise.equipmentRaw,
    );
    if (isShared) {
      return { rows: [], isTruncated: false };
    }
  }
  return { rows, isTruncated: unlinked.length === maxHistoryRows };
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

function trackingMethod(row: { trackingMethodRaw?: string }): "reps" | "duration" {
  return row.trackingMethodRaw === "duration" ? "duration" : "reps";
}

/** "smithMachine" as the app writes it: "Smith Machine". */
export function displayName(raw: string) {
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
