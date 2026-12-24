import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const script = fileURLToPath(new URL("./shared-packages.py", import.meta.url));

// A stand-in xcodebuild that logs each resolve and creates the package folder's content.
function setup(t, { resolveExit = 0 } = {}) {
  const root = mkdtempSync(join(tmpdir(), "shared-packages-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const bin = join(root, "bin");
  const cache = join(root, "cache");
  const log = join(root, "resolves");
  mkdirSync(bin);
  writeFileSync(log, "");
  writeFileSync(
    join(bin, "xcodebuild"),
    `#!/bin/bash
[ "$1" = -version ] && { echo "Xcode \${FAKE_XCODE:-1}"; exit 0; }
echo resolve >> "${log}"
while [ $# -gt 0 ]; do [ "$1" = -clonedSourcePackagesDirPath ] && echo ok > "$2/workspace-state.json"; shift; done
echo "resolver output"
exit ${resolveExit}
`,
  );
  chmodSync(join(bin, "xcodebuild"), 0o755);
  const run = (env = {}) =>
    new Promise((resolve) => {
      execFile(
        script,
        { env: { ...process.env, PATH: `${bin}:${process.env.PATH}`, BAROS_SHARED_PACKAGES: cache, ...env } },
        (error, stdout, stderr) => resolve({ code: error?.code ?? 0, stdout, stderr }),
      );
    });
  return { cache, run, resolves: () => readFileSync(log, "utf8").split("\n").filter(Boolean).length };
}

test("callers at the same time share one folder that is filled once", async (t) => {
  const { cache, run, resolves } = setup(t);
  const results = await Promise.all([run(), run(), run()]);
  assert.deepEqual(results.map((result) => result.code), [0, 0, 0]);
  assert.equal(new Set(results.map((result) => result.stdout)).size, 1);
  const folder = results[0].stdout.trimEnd();
  assert.ok(folder.startsWith(cache) && !folder.includes("\n"), "stdout is only the folder's path");
  assert.ok(existsSync(join(folder, "workspace-state.json")));
  assert.equal(resolves(), 1);
});

test("a failed resolve fails and is tried again next time", async (t) => {
  const { run, resolves } = setup(t, { resolveExit: 65 });
  for (const attempt of [1, 2]) {
    const { code, stdout } = await run();
    assert.equal(code, 1);
    assert.equal(stdout, "");
    assert.equal(resolves(), attempt);
  }
});

test("another Xcode gets its own folder, and only folders unused for days are deleted", async (t) => {
  const { cache, run } = setup(t);
  const first = (await run()).stdout.trim();
  const second = (await run({ FAKE_XCODE: "2" })).stdout.trim();
  assert.notEqual(first, second);
  assert.ok(existsSync(first), "a recently used folder stays");

  const lastWeek = new Date(Date.now() - 7 * 86_400_000);
  utimesSync(join(first, ".ready"), lastWeek, lastWeek);
  await run({ FAKE_XCODE: "2" });
  assert.ok(!existsSync(first));
  assert.deepEqual(readdirSync(cache).filter((name) => !name.startsWith(".")), [second.split("/").pop()]);
});
