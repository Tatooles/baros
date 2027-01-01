import {
  createMcpHandler,
  getOAuthProtectedResourceMetadataUrl,
  originValidationResponse,
  requireBearerAuth,
} from "@modelcontextprotocol/server";
import { httpRouter } from "convex/server";
import { httpAction } from "./_generated/server";
import { clerkTokenVerifier, connectionScopes, ownerFromAuthInfo } from "./mcp/auth";
import { mcpConfig } from "./mcp/config";
import { barosServer } from "./mcp/server";

const http = httpRouter();

// Assistants call from their own servers and normally send no Origin. A browser
// always sends one, so a web page that isn't an assistant's own is refused.
const allowedOriginHostnames = ["claude.ai", "claude.com", "chatgpt.com"];

const mcp = httpAction(async (ctx, request) => {
  const config = mcpConfig();
  if (config === null) {
    return notConfigured();
  }
  const refusedOrigin = originValidationResponse(request, allowedOriginHostnames);
  if (refusedOrigin) {
    return refusedOrigin;
  }

  const authenticate = requireBearerAuth({
    verifier: clerkTokenVerifier(config),
    requiredScopes: connectionScopes,
    resourceMetadataUrl: getOAuthProtectedResourceMetadataUrl(config.resourceUrl),
  });
  const authInfo = await authenticate(request);
  if (authInfo instanceof Response) {
    return authInfo;
  }

  const owner = ownerFromAuthInfo(authInfo);
  const handler = createMcpHandler(() => barosServer(ctx, owner), {
    legacy: "stateless",
    responseMode: "json",
    keepAliveMs: 0,
    maxSubscriptions: 0,
  });
  return await handler.fetch(request, { authInfo });
});

for (const method of ["POST", "GET", "DELETE"] as const) {
  http.route({ path: "/mcp", method, handler: mcp });
}

// Tells an assistant where to sign in (RFC 9728) and what to ask for. With no scopes
// listed, a client may request everything Clerk offers, such as the email address.
const protectedResourceMetadata = httpAction(async () => {
  const config = mcpConfig();
  if (config === null) {
    return notConfigured();
  }
  return Response.json(
    {
      resource: config.resourceUrl.href,
      authorization_servers: [config.issuer],
      scopes_supported: ["openid", ...connectionScopes],
      bearer_methods_supported: ["header"],
      resource_name: "Baros",
    },
    { headers: { "Access-Control-Allow-Origin": "*" } },
  );
});

for (const path of [
  "/.well-known/oauth-protected-resource",
  "/.well-known/oauth-protected-resource/mcp",
]) {
  http.route({ path, method: "GET", handler: protectedResourceMetadata });
}

function notConfigured(): Response {
  return Response.json({ error: "temporarily_unavailable" }, { status: 503 });
}

export default http;
