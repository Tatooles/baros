import { createClerkClient } from "@clerk/backend";
import { isClerkAPIResponseError, TokenVerificationError } from "@clerk/backend/errors";
import {
  OAuthError,
  OAuthErrorCode,
  type AuthInfo,
  type OAuthTokenVerifier,
} from "@modelcontextprotocol/server";
import type { McpConfig } from "./config";

// Clerk's opaque access tokens. Its other format, a JWT, stays valid for up to
// a day after someone disconnects, so it is refused even if Clerk would accept it.
const opaqueTokenPrefix = "oat_";

/**
 * What a connection may do, as its approval screen puts it. Clerk holds the wording
 * (OAuth applications > Scopes) and refuses to sign anyone in for a scope it doesn't
 * have, so create one there before adding it here. Everyone already connected has to
 * approve again to get it.
 */
export const connectionScopes = ["training:read", "templates:create", "exercises:create"];

/**
 * Asks Clerk about the token on every request, so a disconnected assistant is
 * refused on its next call. An outage or a bad secret key throws a plain error,
 * which answers 500: a 401 would tell the assistant to discard a good connection.
 */
export function clerkTokenVerifier(config: McpConfig): OAuthTokenVerifier {
  const clerk = createClerkClient({
    secretKey: config.clerkSecretKey,
    telemetry: { disabled: true },
  });

  return {
    async verifyAccessToken(accessToken): Promise<AuthInfo> {
      if (!accessToken.startsWith(opaqueTokenPrefix)) {
        throw invalidToken();
      }

      let token: Awaited<ReturnType<typeof clerk.idPOAuthAccessToken.verify>>;
      try {
        token = await clerk.idPOAuthAccessToken.verify(accessToken, {
          audience: config.resourceUrl.href,
        });
      } catch (error) {
        if (error instanceof TokenVerificationError || clerkRejectedToken(error)) {
          throw invalidToken();
        }
        throw new Error("Could not verify the access token with Clerk");
      }
      if (token.revoked || token.expired || !token.subject) {
        throw invalidToken();
      }

      return {
        token: accessToken,
        clientId: token.clientId,
        scopes: token.scopes,
        expiresAt: token.expiration ?? undefined,
        resource: config.resourceUrl,
        extra: { ownerTokenIdentifier: `${config.issuer}|${token.subject}` },
      };
    },
  };
}

/** The account the verified token belongs to: the only source of an owner for a tool. */
export function ownerFromAuthInfo(authInfo: AuthInfo): string {
  const owner = authInfo.extra?.ownerTokenIdentifier;
  if (typeof owner !== "string") {
    throw new Error("Verified token has no owner");
  }
  return owner;
}

function invalidToken(): OAuthError {
  return new OAuthError(OAuthErrorCode.InvalidToken, "The access token is not valid");
}

function clerkRejectedToken(error: unknown): boolean {
  return isClerkAPIResponseError(error) && [400, 404, 422].includes(error.status);
}
