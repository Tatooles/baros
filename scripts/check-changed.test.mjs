import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { chmodSync, copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const script = join(dirname(fileURLToPath(import.meta.url)), "check-changed.sh");

// Runs the real script in a temporary repo where `changed` differs from the base. Every tool it
// calls is a stub that logs its arguments, and fails when they contain `failing`.
function check(changed, { failing = "no such command", args = [] } = {}) {
  const directory = mkdtempSync(join(tmpdir(), "check-changed-"));
  try {
    const repo = join(directory, "repo");
    const bin = join(directory, "bin");
    const calls = join(directory, "calls");
    mkdirSync(join(repo, "scripts"), { recursive: true });
    mkdirSync(bin);
    writeFileSync(calls, "");
    for (const tool of ["swift", "xcodebuild", "pnpm", "node"]) {
      const stub = `#!/bin/sh
echo "${tool} $*" >> "${calls}"
echo "output of ${tool} $*"
case "${tool} $*" in *"${failing}"*) exit 3 ;; esac
`;
      writeFileSync(join(bin, tool), stub);
      chmodSync(join(bin, tool), 0o755);
    }
    copyFileSync(script, join(repo, "scripts/check-changed.sh"));
    chmodSync(join(repo, "scripts/check-changed.sh"), 0o755);
    // The real one waits for other builds on this Mac.
    writeFileSync(join(repo, "scripts/build-slot.py"), '#!/bin/sh\nexec "$@"\n');
    chmodSync(join(repo, "scripts/build-slot.py"), 0o755);
    // The real one fills a 4 GB package folder.
    writeFileSync(join(repo, "scripts/shared-packages.py"), "#!/bin/sh\necho packages\n");
    chmodSync(join(repo, "scripts/shared-packages.py"), 0o755);
    writeFileSync(join(repo, "scripts/compile-cache.py"), "#!/bin/sh\n");
    chmodSync(join(repo, "scripts/compile-cache.py"), 0o755);

    const git = (...gitArgs) =>
      execFileSync("git", ["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", ...gitArgs], { cwd: repo });
    git("init", "-q", "-b", "main");
    git("add", "-A");
    git("commit", "-qm", "base");
    for (const path of changed) {
      mkdirSync(dirname(join(repo, path)), { recursive: true });
      writeFileSync(join(repo, path), "changed\n");
    }

    const result = spawnSync("scripts/check-changed.sh", ["--base", "main", ...args], {
      cwd: repo,
      encoding: "utf8",
      env: { ...process.env, PATH: `${bin}:${process.env.PATH}` },
    });
    const summary = result.stdout.split("\n").filter((line) => /^(PASS|FAIL) /.test(line)).sort();
    return { status: result.status, stdout: result.stdout, summary, calls: readFileSync(calls, "utf8").trim().split("\n") };
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
}

const everything = ["BarosCore/A.swift", "convex/sync.ts", "SupportSite/a.ts", "ci_scripts/a.sh"];

test("every affected check runs, and its output is printed under its own heading", () => {
  const { status, stdout, summary } = check(everything);
  assert.equal(status, 0, stdout);
  assert.deepEqual(summary, [
    "PASS  App and test build",
    "PASS  BarosCore build",
    "PASS  BarosCore tests",
    "PASS  Convex tests and typecheck",
    "PASS  SupportSite check and tests",
    "PASS  SupportSite install",
    "PASS  Test hygiene",
    "PASS  Workflow contract tests",
  ]);
  assert.match(stdout, /==> App and test build\noutput of xcodebuild build-for-testing/);
});

test("the two BarosCore test runs split the suite on one pattern, so no test is dropped", () => {
  const runs = check(["BarosCore/A.swift"]).calls.filter((call) => call.startsWith("swift test"));
  const filter = runs.map((run) => run.match(/--filter (\S+)/)?.[1]).filter(Boolean);
  const skip = runs.map((run) => run.match(/--skip (\S+)/)?.[1]).filter(Boolean);
  assert.equal(runs.length, 2);
  assert.equal(filter.length, 1);
  assert.deepEqual(filter, skip);
});

for (const [failing, name] of [
  ["--filter", "BarosCore tests"],
  ["--skip BarosCoreTests", "BarosCore tests"],
  ["build-for-testing", "App and test build"],
  ["convex:typecheck", "Convex tests and typecheck"],
  ["--dir SupportSite test", "SupportSite check and tests"],
  ["ci-workflows.test.mjs", "Workflow contract tests"],
]) {
  test(`a failure in \`${failing}\` fails the run and only "${name}"`, () => {
    const { status, summary } = check(everything, { failing });
    assert.equal(status, 1);
    assert.deepEqual(summary.filter((line) => line.startsWith("FAIL")), [`FAIL  ${name}`]);
  });
}

test("a BarosCore build failure skips its tests and still builds the app", () => {
  const { status, summary, calls } = check(["BarosCore/A.swift"], { failing: "--build-tests" });
  assert.equal(status, 1);
  assert.deepEqual(summary, ["FAIL  BarosCore build", "PASS  App and test build", "PASS  Test hygiene"]);
  assert.ok(!calls.some((call) => call.startsWith("swift test")));
});

test("--skip-build leaves out only the app build", () => {
  const { status, summary } = check(["BarosCore/A.swift"], { args: ["--skip-build"] });
  assert.equal(status, 0);
  assert.deepEqual(summary, ["PASS  BarosCore build", "PASS  BarosCore tests", "PASS  Test hygiene"]);
});
