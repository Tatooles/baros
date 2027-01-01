import { convexTest } from "convex-test";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import schema from "./schema";

const modules = import.meta.glob("./**/*.{ts,js}");

const issuer = "https://clerk.example.com";
const resource = "https://mcp.example.com/mcp";
const metadataUrl = "https://mcp.example.com/.well-known/oauth-protected-resource/mcp";

type ClerkToken = {
  subject: string;
  aud?: string[];
  revoked?: boolean;
  expired?: boolean;
  expiration?: number;
  scopes?: string[];
};

// Clerk's side of the verify call: what it knows about each token right now.
let clerkTokens: Map<string, ClerkToken>;
let clerkFailure: number | null;
const clerkFetch = vi.fn(async (_url: string | URL | Request, init?: RequestInit) => {
  if (clerkFailure !== null) {
    return clerkError(clerkFailure);
  }
  const { access_token } = JSON.parse(String(init?.body));
  const token = clerkTokens.get(access_token);
  if (!token) {
    return clerkError(404);
  }
  return Response.json({
    object: "clerk_idp_oauth_access_token",
    id: "oat_id",
    client_id: "https://claude.ai/oauth/client.json",
    type: "oauth:access_token",
    scopes: ["openid", "training:read", "templates:create", "exercises:create"],
    revoked: false,
    revocation_reason: null,
    expired: false,
    expiration: Math.floor(Date.now() / 1000) + 3600,
    created_at: 1,
    updated_at: 1,
    aud: [resource],
    ...token,
  });
});

function clerkError(status: number) {
  return Response.json({ errors: [{ code: "error", message: "error" }] }, { status });
}

beforeEach(() => {
  clerkTokens = new Map([
    ["oat_a", { subject: "user_a" }],
    ["oat_b", { subject: "user_b" }],
  ]);
  clerkFailure = null;
  clerkFetch.mockClear();
  vi.stubGlobal("fetch", clerkFetch);
  vi.stubEnv("CLERK_JWT_ISSUER_DOMAIN", issuer);
  vi.stubEnv("CLERK_SECRET_KEY", "sk_test_example");
  vi.stubEnv("MCP_RESOURCE_URL", resource);
});

afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
});

function testDb() {
  return convexTest(schema, modules);
}
type TestDb = ReturnType<typeof testDb>;

const protocolVersion = "2025-11-25";

function rpc(t: TestDb, token: string | null, method: string, params: object = {}, headers = {}) {
  return t.fetch("/mcp", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Accept: "application/json, text/event-stream",
      "MCP-Protocol-Version": protocolVersion,
      ...(token === null ? {} : { Authorization: `Bearer ${token}` }),
      ...headers,
    },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
  });
}

/** The JSON-RPC result, whether it came back as JSON or as one SSE event. */
async function resultOf(response: Response) {
  expect(response.status).toBe(200);
  const body = await response.text();
  const data = body.split("\n").find((line) => line.startsWith("data: "));
  return JSON.parse(data ? data.slice("data: ".length) : body).result;
}

async function accountSummary(t: TestDb, token: string) {
  return await resultOf(
    await rpc(t, token, "tools/call", { name: "get_account_summary", arguments: {} }),
  );
}

const synced = { createdAt: 1, updatedAt: 1, deletedAt: null, serverUpdatedAt: 1 };

function addExercise(
  t: TestDb,
  subject: string,
  clientId: string,
  overrides: { deletedAt?: number; isArchived?: boolean } = {},
) {
  return t.run((ctx) =>
    ctx.db.insert("exercises", {
      ...synced,
      ownerTokenIdentifier: `${issuer}|${subject}`,
      clientId,
      seedIdentifier: null,
      name: clientId,
      categoryRaw: "strength",
      equipmentRaw: "barbell",
      primaryMuscleRaw: "Chest",
      notes: "",
      isArchived: false,
      isSeeded: false,
      ...overrides,
    }),
  );
}

function addWorkout(
  t: TestDb,
  subject: string,
  clientId: string,
  overrides: { deletedAt?: number; statusRaw?: "completed" | "discarded" } = {},
) {
  return t.run((ctx) =>
    ctx.db.insert("workoutSessions", {
      ...synced,
      ownerTokenIdentifier: `${issuer}|${subject}`,
      clientId,
      title: "Push Day",
      startedAt: 1,
      endedAt: 2,
      durationSeconds: 1,
      notes: "",
      referenceNotes: null,
      statusRaw: "completed",
      sourceRaw: "blank",
      sourceSessionID: null,
      healthLinkID: null,
      ...overrides,
    }),
  );
}

function markDeletion(t: TestDb, subject: string, createdAt: number) {
  return t.run((ctx) =>
    ctx.db.insert("accountDeletionMarkers", {
      ownerTokenIdentifier: `${issuer}|${subject}`,
      cancellationToken: "cancel",
      createdAt,
      phaseRaw: "started",
    }),
  );
}

describe("sign-in", () => {
  test("a request without a token is told where to sign in", async () => {
    const response = await rpc(testDb(), null, "tools/list");

    expect(response.status).toBe(401);
    expect(response.headers.get("WWW-Authenticate")).toContain(
      `resource_metadata="${metadataUrl}"`,
    );
  });

  test("the metadata names Clerk, the permanent address and only the scopes Baros needs", async () => {
    const t = testDb();
    for (const path of [
      "/.well-known/oauth-protected-resource/mcp",
      "/.well-known/oauth-protected-resource",
    ]) {
      const response = await t.fetch(path);
      expect(response.status).toBe(200);
      expect(await response.json()).toMatchObject({
        resource,
        authorization_servers: [issuer],
        scopes_supported: ["openid", "training:read", "templates:create", "exercises:create"],
      });
    }
  });

  test.each<[string, ClerkToken | null]>([
    ["unknown to Clerk", null],
    ["revoked", { subject: "user_a", revoked: true }],
    ["expired", { subject: "user_a", expired: true }],
    ["past its expiration", { subject: "user_a", expiration: 1 }],
    ["issued for another server", { subject: "user_a", aud: ["https://other.example/mcp"] }],
    ["issued for no server", { subject: "user_a", aud: undefined }],
  ])("refuses a token that is %s", async (_case, token) => {
    if (token) {
      clerkTokens.set("oat_x", token);
    }
    expect((await rpc(testDb(), "oat_x", "tools/list")).status).toBe(401);
  });

  test("refuses a JWT without asking Clerk, since it would outlive a disconnect", async () => {
    clerkTokens.set("eyJhbGciOiJSUzI1NiJ9.e30.sig", { subject: "user_a" });

    const response = await rpc(testDb(), "eyJhbGciOiJSUzI1NiJ9.e30.sig", "tools/list");

    expect(response.status).toBe(401);
    expect(clerkFetch).not.toHaveBeenCalled();
  });

  test.each([["training:read"], ["templates:create"], ["exercises:create"], ["openid"]])(
    "asks for approval again when only %s was approved",
    async (scope) => {
      clerkTokens.set("oat_x", { subject: "user_a", scopes: [scope] });

      const response = await rpc(testDb(), "oat_x", "tools/list");

      expect(response.status).toBe(403);
      const challenge = response.headers.get("WWW-Authenticate");
      expect(challenge).toContain('error="insufficient_scope"');
      expect(challenge).toContain('scope="training:read templates:create exercises:create"');
    },
  );

  test("disconnecting refuses the next request", async () => {
    const t = testDb();
    expect((await rpc(t, "oat_a", "tools/list")).status).toBe(200);

    clerkTokens.set("oat_a", { subject: "user_a", revoked: true });

    expect((await rpc(t, "oat_a", "tools/list")).status).toBe(401);
  });

  test.each([401, 429, 500])(
    "a Clerk failure (%i) is a server error, not a rejected connection",
    async (status) => {
      clerkFailure = status;
      expect((await rpc(testDb(), "oat_a", "tools/list")).status).toBe(500);
    },
  );

  test.each(["CLERK_JWT_ISSUER_DOMAIN", "CLERK_SECRET_KEY", "MCP_RESOURCE_URL"])(
    "refuses everything while %s is unset",
    async (name) => {
      vi.stubEnv(name, "");
      expect((await rpc(testDb(), "oat_a", "tools/list")).status).toBe(503);
    },
  );

  test("refuses a web page that isn't an assistant's own", async () => {
    const t = testDb();
    const from = (origin: string) => rpc(t, "oat_a", "tools/list", {}, { Origin: origin });

    expect((await from("https://evil.example")).status).toBe(403);
    expect((await from("https://claude.ai")).status).toBe(200);
  });
});

describe("protocol", () => {
  test.each(["2025-06-18", "2025-11-25"])("answers a %s client's handshake", async (version) => {
    const result = await resultOf(
      await rpc(
        testDb(),
        "oat_a",
        "initialize",
        {
          protocolVersion: version,
          capabilities: {},
          clientInfo: { name: "test", version: "1" },
        },
        { "MCP-Protocol-Version": version },
      ),
    );
    expect(result).toMatchObject({ protocolVersion: version, serverInfo: { name: "baros" } });
  });

  test("answers a 2026-07-28 client, which has no handshake", async () => {
    const version = "2026-07-28";
    const result = await resultOf(
      await rpc(
        testDb(),
        "oat_a",
        "tools/list",
        {
          _meta: {
            "io.modelcontextprotocol/protocolVersion": version,
            "io.modelcontextprotocol/clientInfo": { name: "test", version: "1" },
            "io.modelcontextprotocol/clientCapabilities": {},
          },
        },
        { "MCP-Protocol-Version": version, "Mcp-Method": "tools/list" },
      ),
    );
    expect(result.tools.length).toBeGreaterThan(0);
  });

  test("every tool has the title and hints the directories require", async () => {
    const { tools } = await resultOf(await rpc(testDb(), "oat_a", "tools/list"));

    expect(tools.length).toBeGreaterThan(0);
    for (const tool of tools) {
      expect(tool.title).toBeTruthy();
      expect(tool.annotations).toMatchObject({
        readOnlyHint: !tool.name.startsWith("create_"),
        destructiveHint: false,
        openWorldHint: false,
      });
    }
  });
});

describe("get_account_summary", () => {
  test("counts what the app shows, for the token's account only", async () => {
    const t = testDb();
    await addExercise(t, "user_a", "bench");
    await addExercise(t, "user_a", "squat");
    await addExercise(t, "user_a", "archived", { isArchived: true });
    await addExercise(t, "user_a", "deleted", { deletedAt: 5 });
    await addWorkout(t, "user_a", "monday");
    await addWorkout(t, "user_a", "discarded", { statusRaw: "discarded" });
    await addWorkout(t, "user_a", "deleted", { deletedAt: 5 });
    await addExercise(t, "user_b", "row");

    expect((await accountSummary(t, "oat_a")).structuredContent).toEqual({
      exercises: { count: 2, isExact: true },
      completedWorkouts: { count: 1, isExact: true },
      templates: { count: 0, isExact: true },
    });
    expect((await accountSummary(t, "oat_b")).structuredContent).toEqual({
      exercises: { count: 1, isExact: true },
      completedWorkouts: { count: 0, isExact: true },
      templates: { count: 0, isExact: true },
    });
  });

  test("ignores an owner sent as tool input", async () => {
    const t = testDb();
    await addExercise(t, "user_b", "row");

    const result = await resultOf(
      await rpc(t, "oat_a", "tools/call", {
        name: "get_account_summary",
        arguments: { ownerTokenIdentifier: `${issuer}|user_b` },
      }),
    );

    expect(result.structuredContent?.exercises.count ?? 0).toBe(0);
  });

  test("refuses an account that is being deleted, but not an abandoned deletion", async () => {
    const t = testDb();
    await markDeletion(t, "user_a", Date.now());
    await markDeletion(t, "user_b", 1);

    const deleting = await accountSummary(t, "oat_a");
    expect(deleting.isError).toBe(true);
    expect(deleting.structuredContent).toBeUndefined();
    expect((await accountSummary(t, "oat_b")).isError).toBeFalsy();
  });
});

describe("deleting the Baros account", () => {
  const createTemplate = (t: TestDb) =>
    rpc(t, "oat_a", "tools/call", {
      name: "create_template",
      arguments: { name: "Push", exerciseIds: ["bench"], requestKey: "request-1" },
    });

  test("ends a connection made before it, for reading and adding", async () => {
    const t = testDb();
    await addExercise(t, "user_a", "bench");
    expect((await accountSummary(t, "oat_a")).isError).toBeFalsy();

    // Baros deletes the synced data first, then the sign-in account.
    await t
      .withIdentity({ tokenIdentifier: `${issuer}|user_a` })
      .action(api.sync.deleteAccountData, { cancellationToken: "cancel" });
    expect((await accountSummary(t, "oat_a")).isError).toBe(true);
    expect((await resultOf(await createTemplate(t))).isError).toBe(true);

    clerkTokens.delete("oat_a");
    expect((await rpc(t, "oat_a", "tools/list")).status).toBe(401);
    expect((await createTemplate(t)).status).toBe(401);
    expect(await t.run((ctx) => ctx.db.query("workoutTemplates").take(1))).toEqual([]);
  });
});

test("tool input and output stay out of the logs", async () => {
  const logs = (["log", "info", "warn", "error", "debug"] as const).map((level) =>
    vi.spyOn(console, level).mockImplementation(() => {}),
  );
  const t = testDb();
  await addExercise(t, "user_a", "bench");
  await addWorkout(t, "user_a", "monday");
  const calls: [string, object][] = [
    ["list_exercises", { search: "bench" }],
    ["get_workouts", { workoutIds: ["monday"] }],
    ["get_exercise_history", { exerciseId: "missing" }],
    ["create_template", { name: "Push", exerciseIds: ["bench"], requestKey: "request-1" }],
    ["create_template", { name: "Push", sets: "3x5 bench" }],
    ["create_exercise", { name: "Bench", equipment: "barbell", muscleGroup: "chest" }],
  ];
  for (const [name, args] of calls) {
    await rpc(t, "oat_a", "tools/call", { name, arguments: args });
  }

  const logged = JSON.stringify(logs.flatMap((log) => log.mock.calls));
  expect(logged).not.toMatch(/bench|monday|push|3x5/i);
  logs.forEach((log) => log.mockRestore());
});
