import { McpServer } from "@modelcontextprotocol/server";
import { z } from "zod";
import { internal } from "../_generated/api";
import type { ActionCtx } from "../_generated/server";

const count = z.object({
  count: z.number(),
  isExact: z.boolean().describe("False when there are more than were counted."),
});

/** One server per request, bound to the account the request's token belongs to. */
export function barosServer(ctx: ActionCtx, ownerTokenIdentifier: string): McpServer {
  const server = new McpServer({ name: "baros", title: "Baros", version: "1.0.0" });

  server.registerTool(
    "get_account_summary",
    {
      title: "Get account summary",
      description:
        "How many exercises, completed workouts and workout templates the signed-in " +
        "person has in Baros, their strength training log. Reflects the last time their " +
        "phone synced, so very recent changes may be missing.",
      inputSchema: z.object({}),
      outputSchema: z.object({
        exercises: count,
        completedWorkouts: count,
        templates: count,
      }),
      annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
    },
    async () => {
      const summary = await ctx.runQuery(internal.mcp.account.summary, {
        ownerTokenIdentifier,
      });
      if (summary === null) {
        return {
          isError: true,
          content: [{ type: "text", text: "This Baros account is being deleted." }],
        };
      }
      return {
        structuredContent: summary,
        content: [{ type: "text", text: JSON.stringify(summary) }],
      };
    },
  );

  return server;
}
