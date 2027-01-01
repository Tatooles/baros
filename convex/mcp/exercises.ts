import { v } from "convex/values";
import { internalMutation } from "../_generated/server";
import { accountDeletionBlocksOwner, findSyncedRecord, upsertExerciseByClientId } from "../sync";
import { displayName, exerciseView, newestExercises } from "./training";

// What the app's pickers offer (ExerciseEquipment.swift, ExerciseMuscleGroup.swift).
// The app shows any other value as "Other".
export const equipment = [
  "barbell",
  "dumbbell",
  "machine",
  "cable",
  "bodyweight",
  "kettlebell",
  "smithMachine",
  "resistanceBand",
  "medicineBall",
  "other",
] as const;
export const muscleGroups = [
  "abductors",
  "adductors",
  "biceps",
  "calves",
  "cardio",
  "chest",
  "core",
  "forearms",
  "fullBody",
  "glutes",
  "hamstrings",
  "lats",
  "lowerBack",
  "lowerBody",
  "neck",
  "other",
  "quads",
  "shoulders",
  "traps",
  "triceps",
  "upperBack",
  "upperBody",
] as const;

/**
 * Adds an exercise to the library of the owner the token was verified for, through
 * the same upsert a phone's upload uses. Returns null while that account is being
 * deleted.
 *
 * As in the app, a name and equipment identify an active exercise. Asking for one
 * that exists returns it, so a retry needs no request key.
 */
export const create = internalMutation({
  args: {
    ownerTokenIdentifier: v.string(),
    name: v.string(),
    equipment: v.string(),
    muscleGroup: v.string(),
    tracks: v.union(v.literal("reps"), v.literal("duration")),
  },
  handler: async (ctx, { ownerTokenIdentifier, equipment, muscleGroup, tracks, ...args }) => {
    if (await accountDeletionBlocksOwner(ctx, ownerTokenIdentifier)) {
      return null;
    }
    const library = await newestExercises(ctx, ownerTokenIdentifier);
    // A phone uploads its whole library on its first sync only if the server has none
    // of it (`BootstrapScope` in SyncCoordinator.swift). An exercise written here
    // before that would keep the built-in ones off the server for good.
    if (library.rows.length === 0) {
      return { problem: "neverSynced" as const };
    }

    const name = args.name.trim().replace(/\s+/g, " ");
    const matches = library.rows.filter(
      (row) =>
        row.deletedAt === null &&
        row.equipmentRaw === equipment &&
        row.name.trim().replace(/\s+/g, " ").toLowerCase() === name.toLowerCase(),
    );
    const active = matches.find((row) => !row.isArchived);
    if (active !== undefined) {
      return { exercise: exerciseView(active), alreadyExisted: true };
    }
    if (matches.length > 0) {
      return { problem: "archived" as const, name: matches[0].name };
    }
    // Past this, a match could be among the rows that weren't read.
    if (library.isTruncated) {
      return { problem: "libraryFull" as const };
    }

    const clientId = crypto.randomUUID();
    const now = Date.now() / 1000; // Synced dates are epoch seconds.
    // As ExerciseEditorView saves a new exercise on the phone.
    await upsertExerciseByClientId(ctx, ownerTokenIdentifier, {
      clientId,
      createdAt: now,
      updatedAt: now,
      deletedAt: null,
      baseUpdatedAt: null,
      seedIdentifier: null,
      name,
      categoryRaw: "strength",
      equipmentRaw: equipment,
      primaryMuscleRaw: displayName(muscleGroup),
      primaryMuscleGroupRaw: muscleGroup,
      notes: "",
      isArchived: false,
      isSeeded: false,
      trackingMethodRaw: tracks,
    });
    const created = await findSyncedRecord(ctx, "exercises", ownerTokenIdentifier, clientId);
    return { exercise: exerciseView(created!), alreadyExisted: false };
  },
});
