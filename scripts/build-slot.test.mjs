import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { once } from "node:events";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, before, test } from "node:test";
import { fileURLToPath } from "node:url";

const script = fileURLToPath(new URL("build-slot.py", import.meta.url));
let directory;

before(async () => {
  directory = await mkdtemp(join(tmpdir(), "build-slots-"));
});
after(() => rm(directory, { recursive: true, force: true }));

function environment(extra = {}) {
  const env = { ...process.env, BAROS_BUILD_SLOTS: "1", BAROS_BUILD_SLOT_DIR: directory, ...extra };
  for (const name of ["CI", "BAROS_BUILD_SLOT_HELD"]) {
    if (!(name in extra)) delete env[name];
  }
  return env;
}

const run = (args, extra) =>
  spawnSync("python3", [script, ...args], { encoding: "utf8", env: environment(extra), timeout: 30_000 });

// Holds the slot until its stdin closes, and resolves once it has it.
async function holdSlot() {
  const holder = spawn("python3", [script, "sh", "-c", "echo held; cat"], {
    env: environment(),
    stdio: ["pipe", "pipe", "ignore"],
  });
  await once(holder.stdout, "data");
  return holder;
}

test("a build waits for the slot and starts when it frees up", async () => {
  const holder = await holdSlot();
  assert.match(run(["--status"]).stdout, /^1 of 1 build slots in use\n.*sh -c echo held/);

  const waiting = spawn("python3", [script, "echo", "built"], { env: environment() });
  let output = "";
  waiting.stdout.on("data", (chunk) => (output += chunk));
  const [message] = await once(waiting.stderr, "data");
  assert.match(String(message), /waiting, 1 of 1 in use/);
  assert.equal(output, "");

  holder.stdin.end();
  const [code] = await once(waiting, "close");
  assert.equal(code, 0);
  assert.equal(output, "built\n");
  assert.match(run(["--status"]).stdout, /^0 of 1/);
});

test("a killed build gives its slot back", async () => {
  const holder = await holdSlot();
  holder.kill("SIGKILL");
  await once(holder, "exit");
  assert.equal(run(["true"]).status, 0);
  holder.stdin.end();
});

test("a build that waited too long starts anyway", async () => {
  const holder = await holdSlot();
  const result = run(["echo", "built"], { BAROS_BUILD_SLOT_MAX_WAIT: "0.1" });
  assert.equal(result.stdout, "built\n");
  assert.match(result.stderr, /starting anyway/);
  holder.stdin.end();
  await once(holder, "close");
});

test("CI, a build inside a slot, and zero slots never queue", async () => {
  const holder = await holdSlot();
  for (const extra of [{ CI: "true" }, { BAROS_BUILD_SLOT_HELD: "1" }, { BAROS_BUILD_SLOTS: "0" }]) {
    const result = run(["echo", "built"], extra);
    assert.equal(result.stdout, "built\n");
    assert.equal(result.stderr, "");
  }
  holder.stdin.end();
  await once(holder, "close");
});

test("the command's exit code comes back", () => {
  assert.equal(run(["sh", "-c", "exit 65"]).status, 65);
});

test("slots follow cores and memory", () => {
  const count = (cores, gigabytes) =>
    spawnSync(
      "python3",
      ["-c", `import runpy; print(runpy.run_path(${JSON.stringify(script)})["slot_count"](${cores}, ${gigabytes} * 1024 ** 3))`],
      { encoding: "utf8", env: environment({ BAROS_BUILD_SLOTS: "" }) },
    ).stdout.trim();
  assert.equal(count(11, 18), "1");
  assert.equal(count(12, 32), "2");
  assert.equal(count(16, 128), "2");
  assert.equal(count(4, 8), "1");
});
