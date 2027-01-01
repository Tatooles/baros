import { type CallToolResult, McpServer } from "@modelcontextprotocol/server";
import { z } from "zod";
import { internal } from "../_generated/api";
import type { ActionCtx } from "../_generated/server";
import { equipment, muscleGroups } from "./exercises";

// Claude cuts a tool result off at about 150,000 characters. Paging keeps results
// far below that; this catches the odd account with enormous workouts or notes.
const maxResultLength = 120_000;

const maxNameLength = 100;
const maxTemplateExercises = 50;

const readOnly = { readOnlyHint: true, destructiveHint: false, openWorldHint: false };

// Not destructive: it only adds, and nothing already saved can change.
const additive = {
  readOnlyHint: false,
  destructiveHint: false,
  idempotentHint: true,
  openWorldHint: false,
};

const lastSync =
  "Reflects the last time the person's phone synced, so very recent changes may be missing.";
const times =
  "Times are in UTC; convert them to the person's time zone before naming a day.";

const count = z.object({
  count: z.number(),
  isExact: z.boolean().describe("False when there are more than were counted."),
});

const exerciseFields = {
  name: z.string(),
  equipment: z.string().nullable(),
  muscleGroup: z.string().nullable(),
};
const loggedExerciseFields = {
  exerciseId: z.string().nullable().describe("Null when it isn't in the exercise library."),
  ...exerciseFields,
};
const workoutFields = {
  id: z.string(),
  title: z.string(),
  startedAt: z.string(),
  durationSeconds: z.number(),
};
const templateFields = {
  id: z.string(),
  name: z.string(),
  exercises: z.array(z.object(loggedExerciseFields)),
};
const libraryExercise = z.object({
  id: z.string(),
  ...exerciseFields,
  tracks: z.enum(["reps", "duration"]),
  isArchived: z.boolean(),
});
const notes = z.string().optional();
const setFields = {
  kind: z.enum(["working", "warmup", "drop", "failure"]),
  weight: z.number().optional().describe("In weightUnit. Missing when none was entered."),
  reps: z.number().optional(),
  durationSeconds: z.number().optional().describe("For timed exercises, instead of reps."),
  rpe: z.number().optional(),
  notes,
};
const weightUnit = z.enum(["lb", "kg"]).describe("The unit of every weight in this result.");
const isTruncated = z
  .boolean()
  .describe("True when there was too much to read, so some items may be missing.");
const nextCursor = z
  .string()
  .nullable()
  .describe("Pass as cursor to get the next page. Null on the last page.");

const dateRange = {
  from: z.iso
    .datetime({ offset: true })
    .optional()
    .describe("Only workouts that started at or after this time, such as 2026-12-01T00:00:00-06:00."),
  to: z.iso
    .datetime({ offset: true })
    .optional()
    .describe("Only workouts that started before this time."),
};
const cursor = z.string().optional().describe("nextCursor from the previous page.");
const offsetCursor = z
  .string()
  .regex(/^\d{1,9}$/)
  .optional()
  .describe("nextCursor from the previous page.");
const limit = (fallback: number, max: number) => z.int().min(1).max(max).default(fallback);

/** One server per request, bound to the account the request's token belongs to. */
export function barosServer(ctx: ActionCtx, ownerTokenIdentifier: string): McpServer {
  const server = new McpServer({ name: "baros", title: "Baros", version: "1.0.0" });

  server.registerTool(
    "get_account_summary",
    {
      title: "Get account summary",
      description:
        "How many exercises, completed workouts and workout templates the signed-in " +
        `person has in Baros, their strength training log. ${lastSync}`,
      inputSchema: z.object({}),
      outputSchema: z.object({
        exercises: count,
        completedWorkouts: count,
        templates: count,
      }),
      annotations: readOnly,
    },
    async () =>
      result(await ctx.runQuery(internal.mcp.account.summary, { ownerTokenIdentifier })),
  );

  server.registerTool(
    "list_exercises",
    {
      title: "List exercises",
      description:
        "The person's Baros exercise library, by name, with each exercise's equipment and " +
        "muscle group. Use it to find the ids get_exercise_history and create_template need. " +
        "To find exercises they haven't trained lately, compare it with list_workouts for " +
        "that period. Empty until Baros on their phone has synced once. " +
        lastSync,
      inputSchema: z.object({
        search: z
          .string()
          .max(200)
          .optional()
          .describe("Words to find in the name, equipment or muscle group."),
        includeArchived: z
          .boolean()
          .default(false)
          .describe("Also list exercises the person has archived, which keep their history."),
        cursor: offsetCursor,
        limit: limit(100, 200),
      }),
      outputSchema: z.object({
        exercises: z.array(libraryExercise),
        isTruncated,
        nextCursor,
      }),
      annotations: readOnly,
    },
    async ({ cursor, ...args }) =>
      offsetResult(
        await ctx.runQuery(internal.mcp.training.exercises, {
          ownerTokenIdentifier,
          offset: Number(cursor ?? 0),
          ...args,
        }),
      ),
  );

  server.registerTool(
    "list_workouts",
    {
      title: "List workouts",
      description:
        "Completed workouts, newest first, with the exercises done in each and how many " +
        "sets were completed. For weights and reps, pass the ids to get_workouts. " +
        `${times} ${lastSync}`,
      inputSchema: z.object({ ...dateRange, cursor, limit: limit(20, 50) }),
      outputSchema: z.object({
        workouts: z.array(
          z.object({
            ...workoutFields,
            exercises: z.array(
              z.object({ ...loggedExerciseFields, completedSets: z.number() }),
            ),
          }),
        ),
        isTruncated,
        nextCursor,
      }),
      annotations: readOnly,
    },
    async ({ from, to, cursor, limit }) =>
      result(
        await ctx.runQuery(internal.mcp.training.workouts, {
          ownerTokenIdentifier,
          ...epochRange({ from, to }),
          paginationOpts: { numItems: limit, cursor: cursor ?? null },
        }),
      ),
  );

  server.registerTool(
    "get_workouts",
    {
      title: "Get workouts",
      description:
        "Every exercise and set in up to 10 workouts, with weight, reps or duration, RPE, " +
        `set kind and notes. Get the ids from list_workouts. ${times} ${lastSync}`,
      inputSchema: z.object({ workoutIds: z.array(z.string().max(100)).min(1).max(10) }),
      outputSchema: z.object({
        weightUnit,
        workouts: z.array(
          z.object({
            ...workoutFields,
            notes,
            exercises: z.array(
              z.object({
                ...loggedExerciseFields,
                notes,
                sets: z.array(
                  z.object({
                    ...setFields,
                    isCompleted: z
                      .boolean()
                      .describe("False when the set was planned but not marked done."),
                  }),
                ),
              }),
            ),
          }),
        ),
        isTruncated,
        notFound: z.array(z.string()).describe("Ids with no completed workout."),
      }),
      annotations: readOnly,
    },
    async ({ workoutIds }) =>
      result(
        await ctx.runQuery(internal.mcp.training.workoutDetails, {
          ownerTokenIdentifier,
          workoutIds,
        }),
      ),
  );

  server.registerTool(
    "get_exercise_history",
    {
      title: "Get exercise history",
      description:
        "One exercise's completed sets in each workout that included it, newest first: what " +
        "the person did last time, or how they are progressing. Get the id from " +
        `list_exercises. ${times} ${lastSync}`,
      inputSchema: z.object({
        exerciseId: z.string().max(100),
        ...dateRange,
        cursor: offsetCursor,
        limit: limit(10, 50).describe("How many workouts to return."),
      }),
      outputSchema: z.object({
        exercise: z.object({ id: z.string(), ...exerciseFields }),
        weightUnit,
        workouts: z.array(
          z.object({
            workoutId: z.string(),
            title: z.string(),
            startedAt: z.string(),
            entries: z
              .array(z.object({ notes, sets: z.array(z.object(setFields)) }))
              .describe("More than one when the exercise appears twice in the workout."),
          }),
        ),
        isTruncated,
        nextCursor,
      }),
      annotations: readOnly,
    },
    async ({ from, to, cursor, ...args }) => {
      const history = await ctx.runQuery(internal.mcp.training.exerciseHistory, {
        ownerTokenIdentifier,
        ...epochRange({ from, to }),
        offset: Number(cursor ?? 0),
        ...args,
      });
      if (history === null) {
        return offsetResult(null);
      }
      if (!history.found) {
        return failure("No exercise has that id. Find it with list_exercises.");
      }
      const { found: _found, ...page } = history;
      return offsetResult(page);
    },
  );

  server.registerTool(
    "list_templates",
    {
      title: "List templates",
      description:
        "The person's workout templates, by name. A Baros template is only a name and an " +
        `ordered list of exercises: it has no target sets, reps or weights. ${lastSync}`,
      inputSchema: z.object({ cursor: offsetCursor, limit: limit(50, 100) }),
      outputSchema: z.object({
        templates: z.array(z.object(templateFields)),
        isTruncated,
        nextCursor,
      }),
      annotations: readOnly,
    },
    async ({ cursor, limit }) =>
      offsetResult(
        await ctx.runQuery(internal.mcp.training.templates, {
          ownerTokenIdentifier,
          offset: Number(cursor ?? 0),
          limit,
        }),
      ),
  );

  server.registerTool(
    "create_template",
    {
      title: "Create template",
      description:
        "Save a new workout template in the person's Baros app. A template is only a name and " +
        "an ordered list of exercises. It can't hold sets, reps, weights, rest, notes or " +
        "supersets, so if the person asked for those, tell them they weren't saved. Use only " +
        "exercises from list_exercises. If more than one could be the exercise they mean, ask " +
        "which. If none fits, offer to add it with create_exercise instead of choosing a " +
        "different exercise. This can't change or delete a template. It appears in the app the " +
        "next time the phone syncs.",
      // Strict, so sets or reps sent along are refused instead of quietly dropped.
      inputSchema: z.strictObject({
        name: z.string().trim().min(1).max(maxNameLength),
        exerciseIds: z
          .array(z.string().max(100))
          .min(1)
          .max(maxTemplateExercises)
          .describe("Ids from list_exercises, in the order the exercises should be done."),
        requestKey: z
          .string()
          .min(8)
          .max(100)
          .describe(
            "A new random value for each template. Send the same one only to retry a call " +
              "that failed, so it can't save the template twice.",
          ),
      }),
      outputSchema: z.object({
        template: z.object(templateFields).describe("Everything that was saved."),
        wasAlreadySaved: z
          .boolean()
          .describe("True when an earlier call with this requestKey saved it."),
      }),
      annotations: additive,
    },
    async (args) => {
      const created = await ctx.runMutation(internal.mcp.templates.create, {
        ownerTokenIdentifier,
        ...args,
      });
      switch (created?.problem) {
        case undefined:
          return result(created);
        case "unknownExercises":
          return failure(
            `Nothing was saved. No exercise has these ids: ${created.ids.join(", ")}. ` +
              "Find ids with list_exercises. If it is empty, the person needs to open Baros " +
              "on their phone and let it sync first.",
          );
        case "archivedExercises":
          return failure(
            "Nothing was saved. The person has archived these exercises, so a new template " +
              `can't use them: ${created.names.join(", ")}.`,
          );
        case "deletedSince":
          return failure(
            "Nothing was saved. This request already saved a template, and the person has " +
              "since deleted it. To save it again, use a new requestKey.",
          );
      }
    },
  );

  server.registerTool(
    "create_exercise",
    {
      title: "Create exercise",
      description:
        "Add a new exercise to the person's Baros library, to use in templates and workouts. " +
        "First search list_exercises, including archived ones: the library may already have it " +
        "under a similar name. Add only exercises the person asked for or agreed to. Name it " +
        "without the equipment, which the app shows beside the name. This can't change or " +
        "delete an exercise. It appears in the app the next time the phone syncs, and " +
        "create_template can use it right away.",
      // Strict, so notes or targets sent along are refused instead of quietly dropped.
      inputSchema: z.strictObject({
        name: z.string().trim().min(1).max(maxNameLength),
        equipment: z.enum(equipment),
        muscleGroup: z.enum(muscleGroups).describe("The main muscle group it trains."),
        tracks: z
          .enum(["reps", "duration"])
          .default("reps")
          .describe("What each set records. Use duration for timed ones, such as a plank."),
      }),
      outputSchema: z.object({
        exercise: libraryExercise.describe("The exercise as it is in the library."),
        alreadyExisted: z
          .boolean()
          .describe(
            "True when the library already had this name and equipment. Nothing was added or " +
              "changed, so its muscle group and tracking may differ from the request.",
          ),
      }),
      annotations: additive,
    },
    async (args) => {
      const created = await ctx.runMutation(internal.mcp.exercises.create, {
        ownerTokenIdentifier,
        ...args,
      });
      switch (created?.problem) {
        case undefined:
          return result(created);
        case "neverSynced":
          return failure(
            "Nothing was saved. The person needs to open Baros on their phone and let it sync " +
              "once first.",
          );
        case "archived":
          return failure(
            `Nothing was saved. The person has archived ${created.name} with this equipment. ` +
              "They can restore it, with its history, from Archived in the app's exercise library.",
          );
        case "libraryFull":
          return failure("Nothing was saved. This library has too many exercises to add more.");
      }
    },
  );

  return server;
}

/** In epoch seconds, as the phone's dates are stored. */
function epochRange({ from, to }: { from?: string; to?: string }) {
  return {
    ...(from === undefined ? {} : { from: Date.parse(from) / 1000 }),
    ...(to === undefined ? {} : { to: Date.parse(to) / 1000 }),
  };
}

function offsetResult(data: ({ nextOffset: number | null } & Record<string, unknown>) | null) {
  if (data === null) {
    return result(null);
  }
  const { nextOffset, ...page } = data;
  return result({ ...page, nextCursor: nextOffset === null ? null : String(nextOffset) });
}

/** Null means the account is being deleted, as every read query reports it. */
function result(data: Record<string, unknown> | null): CallToolResult {
  if (data === null) {
    return failure("This Baros account is being deleted.");
  }
  const text = JSON.stringify(data);
  if (text.length > maxResultLength) {
    return failure("That is too much to return at once. Ask for fewer items.");
  }
  return { structuredContent: data, content: [{ type: "text", text }] };
}

function failure(text: string): CallToolResult {
  return { isError: true, content: [{ type: "text", text }] };
}
