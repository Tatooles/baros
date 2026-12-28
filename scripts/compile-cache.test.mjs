import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const script = fileURLToPath(new URL("./compile-cache.py", import.meta.url));
const run = (env) => execFileSync(script, { encoding: "utf8", env: { ...process.env, ...env } }).trim();

test("the cache is reused until it passes the limit, and the one before stays for running builds", (t) => {
  const cache = mkdtempSync(join(tmpdir(), "compile-cache-"));
  t.after(() => rmSync(cache, { recursive: true, force: true }));
  const env = { BAROS_COMPILE_CACHE: cache, BAROS_COMPILE_CACHE_LIMIT_GB: "0.001" };
  const settings = (number) => `COMPILATION_CACHE_ENABLE_CACHING=YES COMPILATION_CACHE_CAS_PATH=${cache}/${number}`;
  const fill = (number) => writeFileSync(join(cache, `${number}/data`), Buffer.alloc(2 * 1024 * 1024, 1));

  assert.equal(run(env), settings(1));
  assert.equal(run(env), settings(1));
  fill(1);
  assert.equal(run(env), settings(2));
  assert.ok(existsSync(join(cache, "1/data")));
  fill(2);
  assert.equal(run(env), settings(3));
  assert.deepEqual(readdirSync(cache).filter((name) => name !== ".lock").sort(), ["2", "3"]);
});

test("off prints no settings", () => {
  assert.equal(run({ BAROS_COMPILE_CACHE: "off" }), "");
});
