import { v } from "convex/values";
import { internalQuery } from "../_generated/server";
import { accountDeletionBlocksOwner } from "../sync";

// Counts read whole rows, so each stops here instead of scanning a long history.
const countLimit = 1000;

const countValidator = v.object({
  count: v.number(),
  // False when the account has more records than were counted.
  isExact: v.boolean(),
});

/** Basic facts about one account, or null while that account is being deleted. */
export const summary = internalQuery({
  args: { ownerTokenIdentifier: v.string() },
  returns: v.union(
    v.null(),
    v.object({
      exercises: countValidator,
      completedWorkouts: countValidator,
      templates: countValidator,
    }),
  ),
  handler: async (ctx, { ownerTokenIdentifier }) => {
    if (await accountDeletionBlocksOwner(ctx, ownerTokenIdentifier)) {
      return null;
    }

    const [exercises, workouts, templates] = await Promise.all([
      ctx.db
        .query("exercises")
        .withIndex("by_ownerTokenIdentifier_and_serverUpdatedAt", (q) =>
          q.eq("ownerTokenIdentifier", ownerTokenIdentifier),
        )
        .take(countLimit + 1),
      ctx.db
        .query("workoutSessions")
        .withIndex("by_ownerTokenIdentifier_and_serverUpdatedAt", (q) =>
          q.eq("ownerTokenIdentifier", ownerTokenIdentifier),
        )
        .take(countLimit + 1),
      ctx.db
        .query("workoutTemplates")
        .withIndex("by_ownerTokenIdentifier_and_serverUpdatedAt", (q) =>
          q.eq("ownerTokenIdentifier", ownerTokenIdentifier),
        )
        .take(countLimit + 1),
    ]);

    return {
      exercises: countWhere(exercises, (row) => row.deletedAt === null && !row.isArchived),
      completedWorkouts: countWhere(
        workouts,
        (row) => row.deletedAt === null && row.statusRaw === "completed",
      ),
      templates: countWhere(templates, (row) => row.deletedAt === null),
    };
  },
});

function countWhere<Row>(rows: Row[], isShown: (row: Row) => boolean) {
  return {
    count: rows.slice(0, countLimit).filter(isShown).length,
    isExact: rows.length <= countLimit,
  };
}
