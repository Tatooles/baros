/* eslint-disable */
/**
 * Generated `api` utility.
 *
 * THIS CODE IS AUTOMATICALLY GENERATED.
 *
 * To regenerate, run `npx convex dev`.
 * @module
 */

import type * as authSmoke from "../authSmoke.js";
import type * as crons from "../crons.js";
import type * as http from "../http.js";
import type * as lib_auth from "../lib/auth.js";
import type * as mcp_account from "../mcp/account.js";
import type * as mcp_auth from "../mcp/auth.js";
import type * as mcp_config from "../mcp/config.js";
import type * as mcp_exercises from "../mcp/exercises.js";
import type * as mcp_server from "../mcp/server.js";
import type * as mcp_templates from "../mcp/templates.js";
import type * as mcp_training from "../mcp/training.js";
import type * as sync from "../sync.js";
import type * as sync_errors from "../sync/errors.js";
import type * as sync_merge from "../sync/merge.js";
import type * as sync_validators from "../sync/validators.js";
import type * as syncRepair from "../syncRepair.js";

import type {
  ApiFromModules,
  FilterApi,
  FunctionReference,
} from "convex/server";

declare const fullApi: ApiFromModules<{
  authSmoke: typeof authSmoke;
  crons: typeof crons;
  http: typeof http;
  "lib/auth": typeof lib_auth;
  "mcp/account": typeof mcp_account;
  "mcp/auth": typeof mcp_auth;
  "mcp/config": typeof mcp_config;
  "mcp/exercises": typeof mcp_exercises;
  "mcp/server": typeof mcp_server;
  "mcp/templates": typeof mcp_templates;
  "mcp/training": typeof mcp_training;
  sync: typeof sync;
  "sync/errors": typeof sync_errors;
  "sync/merge": typeof sync_merge;
  "sync/validators": typeof sync_validators;
  syncRepair: typeof syncRepair;
}>;

/**
 * A utility for referencing Convex functions in your app's public API.
 *
 * Usage:
 * ```js
 * const myFunctionReference = api.myModule.myFunction;
 * ```
 */
export declare const api: FilterApi<
  typeof fullApi,
  FunctionReference<any, "public">
>;

/**
 * A utility for referencing Convex functions in your app's internal API.
 *
 * Usage:
 * ```js
 * const myFunctionReference = internal.myModule.myFunction;
 * ```
 */
export declare const internal: FilterApi<
  typeof fullApi,
  FunctionReference<any, "internal">
>;

export declare const components: {};
