import { defineSchema, defineTable } from "convex/server";
import { v } from "convex/values";

const nullableString = v.union(v.string(), v.null());
const nullableNumber = v.union(v.number(), v.null());

const syncFields = {
  ownerTokenIdentifier: v.string(),
  clientId: v.string(),
  // 0 marks a placeholder tombstone: the server got the record's delete
  // before the record itself (sync.ts, tombstoneSyncedRecord).
  createdAt: v.number(),
  updatedAt: v.number(),
  deletedAt: nullableNumber,
  serverUpdatedAt: v.number(),
  // Conflict-ordering time (sync/merge.ts). Absent on rows written before it.
  syncOrder: v.optional(v.number()),
};

export default defineSchema({
  accountDeletionMarkers: defineTable({
    ownerTokenIdentifier: v.string(),
    cancellationToken: v.string(),
    createdAt: v.number(),
    phaseRaw: v.optional(
      v.union(
        v.literal("started"),
        v.literal("deleting"),
        v.literal("deletionIncomplete"),
        v.literal("cloudDataDeleted"),
      ),
    ),
    cloudDataDeletedAt: v.optional(v.number()),
  })
    .index("by_ownerTokenIdentifier", ["ownerTokenIdentifier"])
    .index("by_phaseRaw_and_createdAt", ["phaseRaw", "createdAt"])
    .index("by_phaseRaw_and_cloudDataDeletedAt", [
      "phaseRaw",
      "cloudDataDeletedAt",
    ]),

  // One row per record a sync damage repair changed (convex/syncRepair.ts),
  // so a repair can be reviewed and its records restored. It holds row ids
  // and timestamps only: no account identifier and no workout content.
  syncRepairLog: defineTable({
    runId: v.string(),
    damageKind: v.string(),
    tableName: v.string(),
    rowId: v.string(),
    clientId: v.string(),
    before: v.object({
      updatedAt: v.number(),
      deletedAt: nullableNumber,
      serverUpdatedAt: v.number(),
    }),
    after: v.object({
      updatedAt: v.number(),
      deletedAt: nullableNumber,
      serverUpdatedAt: v.number(),
    }),
    repairedAt: v.number(),
  }).index("by_runId", ["runId"]),

  userSettings: defineTable({
    ...syncFields,
    weightUnitRaw: v.union(v.literal("pounds"), v.literal("kilograms")),
    defaultRestTimerSeconds: v.number(),
    hasCompletedOnboarding: v.boolean(),
  })
    .index("by_ownerTokenIdentifier_and_clientId", [
      "ownerTokenIdentifier",
      "clientId",
    ])
    .index("by_ownerTokenIdentifier_and_serverUpdatedAt", [
      "ownerTokenIdentifier",
      "serverUpdatedAt",
    ]),

  exercises: defineTable({
    ...syncFields,
    seedIdentifier: nullableString,
    name: v.string(),
    categoryRaw: v.string(),
    equipmentRaw: v.string(),
    primaryMuscleRaw: v.string(),
    primaryMuscleGroupRaw: v.optional(v.string()),
    notes: v.string(),
    isArchived: v.boolean(),
    isSeeded: v.boolean(),
    trackingMethodRaw: v.optional(v.string()),
  })
    .index("by_ownerTokenIdentifier_and_clientId", [
      "ownerTokenIdentifier",
      "clientId",
    ])
    .index("by_ownerTokenIdentifier_and_serverUpdatedAt", [
      "ownerTokenIdentifier",
      "serverUpdatedAt",
    ]),

  workoutSessions: defineTable({
    ...syncFields,
    title: v.string(),
    startedAt: v.number(),
    endedAt: nullableNumber,
    durationSeconds: v.number(),
    notes: v.string(),
    referenceNotes: nullableString,
    statusRaw: v.union(v.literal("completed"), v.literal("discarded")),
    sourceRaw: v.union(
      v.literal("blank"),
      v.literal("pastWorkout"),
      v.literal("template"),
    ),
    sourceSessionID: nullableString,
    healthLinkID: nullableString,
    sourceTemplateID: v.optional(nullableString),
  })
    // Exactly the workouts History shows, in its order (mcp/training.ts). The
    // full field name would pass Convex's 64-character limit.
    .index("by_owner_and_statusRaw_and_deletedAt_and_startedAt", [
      "ownerTokenIdentifier",
      "statusRaw",
      "deletedAt",
      "startedAt",
    ])
    .index("by_ownerTokenIdentifier_and_clientId", [
      "ownerTokenIdentifier",
      "clientId",
    ])
    .index("by_ownerTokenIdentifier_and_serverUpdatedAt", [
      "ownerTokenIdentifier",
      "serverUpdatedAt",
    ]),

  loggedExercises: defineTable({
    ...syncFields,
    sessionClientId: v.string(),
    exerciseClientId: nullableString,
    orderIndex: v.number(),
    exerciseSnapshotName: v.string(),
    exerciseSnapshotEquipmentRaw: v.optional(v.string()),
    exerciseSnapshotPrimaryMuscleGroupRaw: v.optional(v.string()),
    hasSnapshotMetadata: v.optional(v.boolean()),
    notes: v.string(),
    referenceNotes: nullableString,
    sourceLoggedExerciseID: v.optional(nullableString),
    supersetGroupID: v.optional(nullableString),
    trackingMethodRaw: v.optional(v.string()),
    // Conflict-ordering time for orderIndex and supersetGroupID (sync/merge.ts,
    // FieldScope). Absent until a scoped upload is accepted.
    layoutSyncOrder: v.optional(v.number()),
    // Server-only published timestamps still able to outrank the note (#480).
    publishedVersions: v.optional(v.array(v.number())),
  })
    .index("by_ownerTokenIdentifier_and_clientId", [
      "ownerTokenIdentifier",
      "clientId",
    ])
    .index("by_ownerTokenIdentifier_and_sessionClientId", [
      "ownerTokenIdentifier",
      "sessionClientId",
    ])
    .index("by_ownerTokenIdentifier_and_exerciseClientId", [
      "ownerTokenIdentifier",
      "exerciseClientId",
    ])
    .index("by_ownerTokenIdentifier_and_serverUpdatedAt", [
      "ownerTokenIdentifier",
      "serverUpdatedAt",
    ]),

  workoutTemplates: defineTable({
    ...syncFields,
    name: v.string(),
    entries: v.array(
      v.object({
        id: v.string(),
        exerciseClientId: nullableString,
        exerciseSnapshotName: v.string(),
        exerciseSnapshotEquipmentRaw: v.string(),
        exerciseSnapshotPrimaryMuscleGroupRaw: v.string(),
        supersetGroupID: nullableString,
      }),
    ),
  })
    .index("by_ownerTokenIdentifier_and_clientId", [
      "ownerTokenIdentifier",
      "clientId",
    ])
    .index("by_ownerTokenIdentifier_and_serverUpdatedAt", [
      "ownerTokenIdentifier",
      "serverUpdatedAt",
    ]),

  loggedSets: defineTable({
    ...syncFields,
    loggedExerciseClientId: v.string(),
    orderIndex: v.number(),
    weight: nullableNumber,
    reps: nullableNumber,
    rpe: nullableNumber,
    kindRaw: v.union(
      v.literal("working"),
      v.literal("warmup"),
      v.literal("drop"),
      v.literal("failure"),
    ),
    isCompleted: v.boolean(),
    completedAt: nullableNumber,
    notes: v.string(),
    healthLinkID: nullableString,
    sourceLoggedSetID: v.optional(nullableString),
    durationSeconds: v.optional(nullableNumber),
  })
    .index("by_ownerTokenIdentifier_and_clientId", [
      "ownerTokenIdentifier",
      "clientId",
    ])
    .index("by_ownerTokenIdentifier_and_loggedExerciseClientId", [
      "ownerTokenIdentifier",
      "loggedExerciseClientId",
    ])
    .index("by_ownerTokenIdentifier_and_serverUpdatedAt", [
      "ownerTokenIdentifier",
      "serverUpdatedAt",
    ]),
});
