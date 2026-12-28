export type McpConfig = {
  // Clerk's issuer, exactly as auth.config.ts trusts it. Half of every
  // ownerTokenIdentifier, so it must match the app's sign-in tokens verbatim.
  issuer: string;
  clerkSecretKey: string;
  // The address assistants connect to, which is not where this code is hosted
  // (docs/adr/0005). Tokens are issued for it, so it can't come from the request.
  resourceUrl: URL;
};

/** Null until every variable is set, so a deployment without them refuses all requests. */
export function mcpConfig(): McpConfig | null {
  const issuer = process.env.CLERK_JWT_ISSUER_DOMAIN;
  const clerkSecretKey = process.env.CLERK_SECRET_KEY;
  const resourceUrl = process.env.MCP_RESOURCE_URL;
  if (!issuer || !clerkSecretKey || !resourceUrl) {
    return null;
  }
  return { issuer, clerkSecretKey, resourceUrl: new URL(resourceUrl) };
}
