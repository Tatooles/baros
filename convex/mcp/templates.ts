import { v } from "convex/values";
import { internalMutation } from "../_generated/server";
import { accountDeletionBlocksOwner, findSyncedRecord, upsertWorkoutTemplateByClientId } from "../sync";
import { templateView, visibleExercise } from "./training";

/**
 * Saves a new template for the owner the token was verified for, through the same
 * upsert a phone's upload uses. Returns null while that account is being deleted.
 *
 * It only links exercises the account already has, and never adds one. A phone
 * uploads every built-in exercise on its first sync, but only the unclaimed ones if
 * the server already has any exercise (`BootstrapScope` in SyncCoordinator.swift).
 * One written here before that sync would leave the rest of the library off the
 * server, and one written during it would become a duplicate.
 */
export const create = internalMutation({
  args: {
    ownerTokenIdentifier: v.string(),
    requestKey: v.string(),
    name: v.string(),
    exerciseIds: v.array(v.string()),
  },
  handler: async (ctx, { ownerTokenIdentifier, requestKey, exerciseIds, ...args }) => {
    if (await accountDeletionBlocksOwner(ctx, ownerTokenIdentifier)) {
      return null;
    }
    const name = args.name.trim().replace(/\s+/g, " ");
    const clientId = await requestUUID([ownerTokenIdentifier, requestKey, name, ...exerciseIds]);
    const saved = await findSyncedRecord(ctx, "workoutTemplates", ownerTokenIdentifier, clientId);
    if (saved !== null) {
      return saved.deletedAt === null
        ? { template: await templateView(ctx, saved), wasAlreadySaved: true }
        : { problem: "deletedSince" as const };
    }

    const found = await Promise.all(
      exerciseIds.map((id) => visibleExercise(ctx, ownerTokenIdentifier, id)),
    );
    const unknown = exerciseIds.filter((_, index) => found[index] === null);
    if (unknown.length > 0) {
      return { problem: "unknownExercises" as const, ids: [...new Set(unknown)] };
    }
    const exercises = found.filter((exercise) => exercise !== null);
    const archived = exercises.filter((exercise) => exercise.isArchived);
    if (archived.length > 0) {
      return {
        problem: "archivedExercises" as const,
        names: [...new Set(archived.map((exercise) => exercise.name))],
      };
    }

    const now = Date.now() / 1000; // Synced dates are epoch seconds.
    await upsertWorkoutTemplateByClientId(ctx, ownerTokenIdentifier, {
      clientId,
      createdAt: now,
      updatedAt: now,
      deletedAt: null,
      baseUpdatedAt: null,
      name,
      // As WorkoutTemplateEntry(exercise:) fills them in on the phone.
      entries: exercises.map((exercise) => ({
        id: crypto.randomUUID(),
        exerciseClientId: exercise.clientId,
        exerciseSnapshotName: exercise.name,
        exerciseSnapshotEquipmentRaw: exercise.equipmentRaw,
        exerciseSnapshotPrimaryMuscleGroupRaw: exercise.primaryMuscleGroupRaw ?? "other",
        supersetGroupID: null,
      })),
    });
    const created = await findSyncedRecord(ctx, "workoutTemplates", ownerTokenIdentifier, clientId);
    return { template: await templateView(ctx, created!), wasAlreadySaved: false };
  },
});

/**
 * The same id for the same request from the same account, so a retry finds the template the first try
 * saved. The contents count too: an assistant that reuses a key for a different
 * template must not be told the new one was saved.
 */
async function requestUUID(request: string[]) {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(JSON.stringify(request)),
  );
  const bytes = new Uint8Array(digest).slice(0, 16);
  bytes[6] = (bytes[6] & 0x0f) | 0x80; // UUID version 8, for custom contents.
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = [...bytes].map((byte) => byte.toString(16).padStart(2, "0")).join("");
  return hex.replace(/^(.{8})(.{4})(.{4})(.{4})(.{12})$/, "$1-$2-$3-$4-$5");
}
