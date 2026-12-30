# Connect assistants through one Baros-owned MCP endpoint

Status: Accepted by Kevin on 2026-12-05, in the refresh of #351.

## Decision

Every Connected Assistant (ChatGPT, Claude, Gemini, Grok) reaches Baros through
one remote MCP server at a permanent address on Baros's own domain, forwarded
through Vercel. Saved Assistant Connections and directory listings store that
address, so the server behind it can move between a Convex HTTP action and a
Vercel function without anyone reconnecting or a listing being resubmitted.

People sign in with their Baros (Clerk) account. The server verifies the Clerk
OAuth token itself and derives the same `tokenIdentifier` the app's data is
stored under. The owner never comes from tool input.

Assistants can read and add, never change or delete. A bad tool call can't
destroy existing data.

Each kind of access is a named Clerk scope, so the approval screen says what an
assistant may do. A later kind, such as logging workouts, gets its own scope, and
people already connected approve it before it works for them.

Disconnecting ends access on the next request. The server doesn't trust a
self-contained access token for its full lifetime; it uses opaque tokens or
checks revocation with Clerk.

Client ID Metadata Documents are on. Dynamic client registration, an anonymous
public write endpoint, stays off until an assistant that requires it (Gemini)
is supported.

## Considered options

- **`convex.site` address:** free, but ties every saved connection to Convex.
  Rejected because moving would disconnect everyone.
- **`@convex-dev/mcp`:** a ready-made Convex component, but it runs its own
  OAuth server. People would sign in twice, and the owner would map to a second
  identity instead of the app's `tokenIdentifier`.
- **Clerk's default JWT access tokens without a revocation check:** cheaper per
  request, but a disconnected assistant could keep reading for up to a day.
