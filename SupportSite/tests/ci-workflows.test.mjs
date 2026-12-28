import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmod, mkdtemp, readdir, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { parse } from "yaml";

const repositoryRoot = process.env.CI_WORKFLOW_ROOT
  ? pathToFileURL(`${process.env.CI_WORKFLOW_ROOT}/`)
  : new URL("../../", import.meta.url);
const appPaths = [
  ".github/workflows/app-ci.yml",
  "Baros/**",
  "BarosCore/**",
  "BarosLiveActivity/**",
  "BarosWatch/**",
  "BarosTests/**",
  "BarosUITests/**",
  "Baros.xcodeproj/**",
  "LiftingLog.xcodeproj/**",
  "ci_scripts/**",
  "Config/**",
  "scripts/xcode/**",
  "convex/auth.config.ts",
  "convex/syncSim/merge-vectors.json",
];
const convexPaths = [
  ".github/workflows/convex-ci.yml",
  "convex/**",
  "package.json",
  "pnpm-lock.yaml",
  "vitest.config.ts",
];
const supportSitePaths = [
  ".github/workflows/support-site-ci.yml",
  "SupportSite/**",
  "docs/release/app-store/**",
  "docs/release/app-store-submission-pack.md",
  "docs/release/listing.json",
  "docs/release/listing-approved.json",
  "BarosUITests/MarketingScreenshotTests.swift",
];
const requiredGateCondition = [
  "${{ always() && (needs.app-changes.result != 'success'",
  "|| needs.app-changes.outputs.changed == 'true') }}",
].join(" ");
const requiredGateRunner = (mac) => [
  "${{ needs.app-changes.outputs.changed == 'true'",
  `&& '${mac}' || 'ubuntu-latest' }}`,
].join(" ");

async function readWorkflow(name) {
  const source = await readFile(
    new URL(`.github/workflows/${name}`, repositoryRoot),
    "utf8",
  );
  return parse(source);
}

function assertPinnedAction(uses, action) {
  assert.match(
    uses ?? "",
    new RegExp(`^${action.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}@[0-9a-f]{40}$`),
    `${action} must be pinned to a full 40-character commit SHA`,
  );
}

function classifierPaths(script) {
  const match = script.match(/git diff --quiet "\$\{diff_range\}" -- \\\n([\s\S]*?); then/);
  assert.notEqual(match, null, "app classifier must use git diff with an explicit path set");

  return match[1]
    .split("\n")
    .map((line) => line.trim().replace(/ \\$/, "").replace(/^['"]|['"]$/g, ""))
    .filter(Boolean);
}

function requireFailClosedGate(job, mac) {
  assert.equal(job.needs, "app-changes");
  assert.equal(job.if, requiredGateCondition);
  assert.equal(job["runs-on"], requiredGateRunner(mac));

  const guard = job.steps.find(
    (step) => step.name === "Require successful app change classification",
  );
  assert.deepEqual(guard, {
    name: "Require successful app change classification",
    if: "needs.app-changes.result != 'success'",
    run: "exit 1",
  });
}

test("required iOS gates fail closed when app-change classification fails or is cancelled", async () => {
  const workflow = await readWorkflow("app-ci.yml");

  requireFailClosedGate(workflow.jobs["baros-core-tests"], "macos-26-intel");
  requireFailClosedGate(workflow.jobs["ios-tests"], "macos-26");
});

test("ios-unit-tests and ios-ui-smoke pass only when their part of ios-tests passed", async () => {
  const { jobs } = await readWorkflow("app-ci.yml");
  const iosTests = jobs["ios-tests"];
  const stepWithId = (id) => iosTests.steps.find((step) => step.id === id);

  assert.equal(
    iosTests.steps.filter((step) => /xcodebuild (build-for-testing|build|test)\s/.test(step.run ?? "")).length,
    1,
    "the app must be built once for both checks",
  );

  for (const [name, output, stepId] of [
    ["ios-unit-tests", "unit-tests", "unit"],
    ["ios-ui-smoke", "ui-smoke", "smoke-count"],
  ]) {
    // Branch protection requires these checks by name.
    const job = jobs[name];
    assert.equal(job.name, name);
    assert.deepEqual(job.needs, ["app-changes", "ios-tests"]);
    assert.equal(job.if, requiredGateCondition);
    assert.equal(job["runs-on"], "ubuntu-latest");
    assert.equal(job.steps.length, 1);
    assert.equal(job.steps[0].env.RESULT, `\${{ needs.ios-tests.outputs.${output} }}`);
    assert.equal(iosTests.outputs[output], `\${{ steps.${stepId}.outputs.result }}`);
    // The result is the step's last command, so anything that fails first leaves it empty.
    assert.match(stepWithId(stepId).run, /\necho "result=passed" >> "\$\{GITHUB_OUTPUT\}"\n$/);

    for (const [result, status] of [["passed", 0], ["", 1], ["failed", 1]]) {
      const run = spawnSync("bash", ["-e", "-c", job.steps[0].run], { env: { ...process.env, RESULT: result } });
      assert.equal(run.status, status, `${name} with result "${result}"`);
    }
  }

  assert.equal(stepWithId("smoke").if, "${{ !cancelled() && steps.build.outcome == 'success' }}");
});

test("BarosCore package tests run once on macOS without a simulator", async () => {
  const workflow = await readWorkflow("app-ci.yml");
  const job = workflow.jobs["baros-core-tests"];
  const steps = job.steps;
  const testStep = steps.find((step) => step.name === "Run BarosCore package tests");

  // Branch protection requires this check by name.
  assert.equal(job.name, "baros-core-tests");
  assert.ok(testStep, "baros-core-tests must run the package tests");
  assert.equal(
    testStep.run,
    'set -o pipefail\nswift test --package-path BarosCore 2>&1 | tee "${RUNNER_TEMP}/BarosCoreTests.log"\n',
  );
  assert.ok(
    steps.every((step) => !step.run?.includes("retry")),
    "package test failures must fail the job instead of retrying",
  );
  assert.ok(
    steps.every((step) => !step.run?.includes("xcodebuild")),
    "the package gate must not build the app or boot a simulator",
  );
});

test("required iOS gates retry failed tests and report retries that passed", async () => {
  const workflow = await readWorkflow("app-ci.yml");

  const steps = workflow.jobs["ios-tests"].steps;
  for (const [stepId, bundle] of [["unit", "BarosTests"], ["smoke", "BarosUISmoke"]]) {
    const testIndex = steps.findIndex((step) => step.id === stepId);

    assert.match(steps[testIndex].run, /xcodebuild test-without-building/);
    assert.match(steps[testIndex].run, /-retry-tests-on-failure/);
    assert.match(steps[testIndex].run, /-test-iterations 2/);
    assert.equal(
      steps[testIndex + 1].run,
      `python3 ci_scripts/report_retried_tests.py "\${RUNNER_TEMP}/${bundle}.xcresult"`,
    );
  }
});

test("iOS workflows and check-changed.sh fail on an out-of-date Package.resolved", async () => {
  const appCI = await readWorkflow("app-ci.yml");
  const nightly = await readWorkflow("ios-ui-nightly.yml");
  const checkChanged = await readFile(new URL("scripts/check-changed.sh", repositoryRoot), "utf8");

  for (const [label, job] of [
    ["app-ci.yml ios-tests", appCI.jobs["ios-tests"]],
    ["ios-ui-nightly.yml ios-ui-shard", nightly.jobs["ios-ui-shard"]],
  ]) {
    const resolveStep = job.steps.find((step) => step.name === "Resolve Swift packages");
    assert.ok(resolveStep, `${label} must resolve Swift packages`);
    assert.match(
      resolveStep.run,
      /-disableAutomaticPackageResolution/,
      `${label} must disable automatic package resolution so stale Package.resolved fails before Xcode Cloud`,
    );
  }

  assert.match(
    checkChanged,
    /-disableAutomaticPackageResolution/,
    "scripts/check-changed.sh must disable automatic package resolution",
  );
});

test("iOS workflows turn off unused simulator services before the simulator boots", async () => {
  const { jobs } = await readWorkflow("app-ci.yml");
  const boot = jobs["ios-tests"].steps.find((step) => step.run?.includes("simctl boot"));
  assert.match(boot.run, /ci_scripts\/slim_simulator\.sh "\$\{udid\}"\n\s*xcrun simctl boot "\$\{udid\}"\n$/);

  // Xcode starts the nightly's simulator, so the services must be off before the test step.
  const nightly = (await readWorkflow("ios-ui-nightly.yml")).jobs["ios-ui-shard"].steps;
  const slim = nightly.findIndex((step) => step.run?.includes('ci_scripts/slim_simulator.sh "${udid}"'));
  assert.ok(slim >= 0 && slim < nightly.findIndex((step) => step.run?.includes("xcodebuild test")));

  // The app uses Apple Health and Live Activities, so their services must stay on.
  const profile = JSON.parse(await readFile(new URL("ci_scripts/simulator-services.json", repositoryRoot), "utf8"));
  assert.ok(profile.except.includes("health"));
  for (const service of ["com.apple.chronod", "com.apple.liveactivitiesd"]) {
    assert.ok(profile.keep.includes(service), `${service} must stay on`);
  }
});

test("slim_simulator.sh never runs an unverified download and never fails the job", async () => {
  const script = fileURLToPath(new URL("ci_scripts/slim_simulator.sh", repositoryRoot));
  const bin = await mkdtemp(join(tmpdir(), "slim-simulator-"));
  const calls = join(bin, "calls");
  const fake = async (name, body) => {
    await writeFile(join(bin, name), `#!/usr/bin/env bash\n${body}\n`);
    await chmod(join(bin, name), 0o755);
  };
  const run = async ({ curl = 0, checksum = 0, simslim = 0 }) => {
    await writeFile(calls, "");
    await fake("curl", `exit ${curl}`);
    await fake("shasum", `exit ${checksum}`);
    // Stands in for unpacking: the folder after -C gets a simslim that records its arguments.
    await fake("tar", `printf '#!/usr/bin/env bash\\necho "$*" >> "${calls}"\\nexit ${simslim}\\n' > "$4/simslim"; chmod +x "$4/simslim"`);
    const result = spawnSync("bash", [script, "UDID"], {
      encoding: "utf8",
      env: { ...process.env, PATH: `${bin}:${process.env.PATH}` },
    });
    return { status: result.status, warned: result.stdout.includes("::warning::"), calls: await readFile(calls, "utf8") };
  };

  try {
    const passing = await run({});
    assert.equal(passing.status, 0);
    assert.equal(passing.warned, false);
    assert.match(passing.calls, /^on UDID --no-boot --profile \S+\/ci_scripts\/simulator-services\.json\n$/);

    for (const failure of [{ curl: 22 }, { checksum: 1 }]) {
      assert.deepEqual(await run(failure), { status: 0, warned: true, calls: "" });
    }
    const failedTool = await run({ simslim: 1 });
    assert.equal(failedTool.status, 0);
    assert.equal(failedTool.warned, true);
  } finally {
    await rm(bin, { recursive: true, force: true });
  }
});

test("pull requests reuse main's compiled code, and main always compiles from scratch", async () => {
  const { jobs } = await readWorkflow("app-ci.yml");
  const usesCache = (step, action) => step.uses?.startsWith(`actions/cache/${action}@`);
  const compilePath = "${{ runner.temp }}/XcodeCompileCache";

  const { steps } = jobs["ios-tests"];
  const restore = steps.find((step) => usesCache(step, "restore") && step.with.path === compilePath);
  assert.equal(restore.if, "github.event_name == 'pull_request'", "main must compile from scratch");
  assert.match(restore.with.key, /-xcode26\.5-\$\{\{ github\.sha \}\}$/, "a new Xcode must start a new cache");

  // Compiled code is reused only when these paths match the ones main saved.
  const build = steps.find((step) => step.id === "build").run;
  assert.match(build, /-derivedDataPath "\$\{RUNNER_TEMP\}\/BarosDerivedData"/);
  assert.match(build, /-clonedSourcePackagesDirPath "\$\{RUNNER_TEMP\}\/SourcePackages"/);
  assert.match(build, /COMPILATION_CACHE_CAS_PATH="\$\{RUNNER_TEMP\}\/XcodeCompileCache"/);

  const saves = Object.values(jobs).flatMap((job) => job.steps).filter((step) => usesCache(step, "save"));
  assert.equal(saves.length, 2);
  for (const step of saves) {
    assert.match(step.if, /!cancelled\(\) && github\.event_name == 'push'/, `${step.name} must run only on main`);
  }
});

test("app classification uses the correct comparison for pull requests and pushes", async () => {
  const workflow = await readWorkflow("app-ci.yml");
  const classifier = workflow.jobs["app-changes"].steps.find((step) => step.id === "detect");

  assert.match(
    classifier.run,
    /if \[\[ "\$\{EVENT_NAME\}" == "pull_request" \]\]; then\n\s+diff_range="\$\{BASE_SHA\}\.\.\.\$\{HEAD_SHA\}"\n\s*else\n\s+diff_range="\$\{BASE_SHA\}\.\.\$\{HEAD_SHA\}"\n\s*fi/,
  );
});

test("app classification is always reported and preserves its decision polarity", async () => {
  const workflow = await readWorkflow("app-ci.yml");
  const appChanges = workflow.jobs["app-changes"];
  const classifier = appChanges.steps.find((step) => step.id === "detect");
  const checkout = appChanges.steps.find(
    (step) => step.name === "Check out repository history",
  );

  assert.equal(workflow.on.pull_request, null);
  assert.deepEqual(workflow.on.push.branches, ["main"]);
  assert.equal(
    appChanges.outputs.changed,
    "${{ steps.tested.outputs.already == 'true' && 'false' || steps.detect.outputs.changed }}",
  );
  const { uses: checkoutUses, ...checkoutRest } = checkout;
  assertPinnedAction(checkoutUses, "actions/checkout");
  assert.deepEqual(checkoutRest, {
    name: "Check out repository history",
    with: { "fetch-depth": 0 },
  });
  assert.deepEqual(classifier.env, {
    BASE_SHA: "${{ github.event.pull_request.base.sha || github.event.before }}",
    EVENT_NAME: "${{ github.event_name }}",
    HEAD_SHA: "${{ github.event.pull_request.head.sha || github.sha }}",
  });
  assert.match(
    classifier.run,
    /; then\n\s+echo "changed=false" >> "\$\{GITHUB_OUTPUT\}"\n\s*else\n\s+echo "changed=true" >> "\$\{GITHUB_OUTPUT\}"\n\s*fi\n?$/,
  );
});

test("a push to main skips the app jobs only when its pull request passed on the same files", async () => {
  const workflow = await readWorkflow("app-ci.yml");
  const step = workflow.jobs["app-changes"].steps.find(({ id }) => id === "tested");
  const required = ["baros-core-tests", "ios-unit-tests", "ios-ui-smoke"];
  const directory = await mkdtemp(join(tmpdir(), "tested-tree-"));
  const git = (...args) => {
    const result = spawnSync("git", ["-c", "user.name=t", "-c", "user.email=t@example.com", ...args], {
      cwd: directory,
      encoding: "utf8",
    });
    assert.equal(result.status, 0, result.stderr);
    return result.stdout.trim();
  };

  assert.equal(step.if, "github.event_name == 'push' && steps.detect.outputs.changed == 'true'");

  try {
    git("init", "--quiet");
    git("remote", "add", "origin", directory);
    const commit = async (contents) => {
      await writeFile(join(directory, "file"), contents);
      git("add", "file");
      git("commit", "--quiet", "--allow-empty", "-m", contents);
      return git("rev-parse", "HEAD");
    };
    const pullSha = await commit("tested");
    git("update-ref", "refs/pull/7/head", pullSha);
    const sameFiles = await commit("tested");
    const otherFiles = await commit("something else landed first");

    // The fake gh runs the step's own --jq filters over canned JSON, so the filters are tested too.
    const bin = await mkdtemp(join(tmpdir(), "tested-tree-bin-"));
    await writeFile(
      join(bin, "gh"),
      [
        "#!/usr/bin/env bash",
        '[[ "$FAKE_GH_EXIT" == 0 ]] || exit "$FAKE_GH_EXIT"',
        '[[ "$2" == */pulls ]] && json="$FAKE_PULLS" || json="$FAKE_CHECKS"',
        `printf '%s' "$json" | jq -r "$4"`,
        "",
      ].join("\n"),
    );
    await chmod(join(bin, "gh"), 0o755);

    const run = async ({ sha = sameFiles, mergeSha = sha, passing = required, app = "github-actions", ghExit = 0 }) => {
      const output = join(bin, "output");
      await writeFile(output, "");
      const result = spawnSync("bash", ["-e", "-c", step.run], {
        cwd: directory,
        encoding: "utf8",
        env: {
          ...process.env,
          PATH: `${bin}:${process.env.PATH}`,
          GH_REPO: "owner/repo",
          HEAD_SHA: sha,
          FAKE_GH_EXIT: String(ghExit),
          FAKE_PULLS: JSON.stringify([{ number: 7, merge_commit_sha: mergeSha, head: { sha: pullSha } }]),
          FAKE_CHECKS: JSON.stringify({
            check_runs: required.map((name) => ({
              name,
              app: { slug: app },
              conclusion: passing.includes(name) ? "success" : "skipped",
            })),
          }),
          GITHUB_OUTPUT: output,
          GITHUB_STEP_SUMMARY: join(bin, "summary"),
        },
      });
      assert.equal(result.status, 0, result.stderr);
      return readFile(output, "utf8");
    };

    assert.equal(await run({}), "already=true\n");
    assert.equal(await run({ sha: otherFiles }), "", "main has files the pull request didn't test");
    assert.equal(await run({ passing: required.slice(1) }), "", "a required check didn't pass");
    assert.equal(await run({ app: "someone-else" }), "", "only GitHub Actions checks count");
    assert.equal(await run({ mergeSha: "abc" }), "", "a direct push has no merged pull request");
    assert.equal(await run({ ghExit: 1 }), "", "an API failure runs the tests");
    await rm(bin, { recursive: true, force: true });
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
});

test("push triggers and pull-request classification cover the same app paths", async () => {
  const workflow = await readWorkflow("app-ci.yml");
  const classifier = workflow.jobs["app-changes"].steps.find((step) => step.id === "detect");

  assert.deepEqual(workflow.on.push.paths, appPaths);
  assert.deepEqual(classifierPaths(classifier.run), appPaths);
});

test("the lightweight classifier always runs the workflow contract tests", async () => {
  const workflow = await readWorkflow("app-ci.yml");
  const classifierSteps = workflow.jobs["app-changes"].steps;
  const pnpmIndex = classifierSteps.findIndex((step) => step.name === "Set up pnpm");
  const nodeIndex = classifierSteps.findIndex((step) => step.name === "Set up Node.js");
  const installIndex = classifierSteps.findIndex(
    (step) => step.name === "Install workflow test dependencies",
  );
  const contractIndex = classifierSteps.findIndex(
    (step) => step.name === "Validate CI workflow contracts",
  );

  const { uses: pnpmUses, ...pnpmRest } = classifierSteps[pnpmIndex];
  assertPinnedAction(pnpmUses, "pnpm/action-setup");
  assert.deepEqual(pnpmRest, {
    name: "Set up pnpm",
    with: { version: "10.26.1" },
  });
  const { uses: nodeUses, ...nodeRest } = classifierSteps[nodeIndex];
  assertPinnedAction(nodeUses, "actions/setup-node");
  assert.deepEqual(nodeRest, {
    name: "Set up Node.js",
    with: { "node-version": "22.12.0" },
  });
  assert.deepEqual(classifierSteps[installIndex], {
    name: "Install workflow test dependencies",
    run: "pnpm --dir SupportSite install --frozen-lockfile",
  });
  assert.ok(
    pnpmIndex < nodeIndex && nodeIndex < installIndex && installIndex < contractIndex,
    "workflow test dependencies must be installed before the contract tests run",
  );
  assert.deepEqual(classifierSteps[contractIndex], {
    name: "Validate CI workflow contracts",
    run: "node --test SupportSite/tests/ci-workflows.test.mjs",
  });
});

// Required checks must report on every PR, so the pull_request trigger has no path filter.
test("Support Site CI runs on every pull request and on pushes to its release surface", async () => {
  const workflow = await readWorkflow("support-site-ci.yml");

  assert.ok("pull_request" in workflow.on);
  assert.equal(workflow.on.pull_request?.paths, undefined);
  assert.deepEqual(workflow.on.push.paths, supportSitePaths);
});

test("Convex CI runs on every pull request and on pushes to its backend surface", async () => {
  const workflow = await readWorkflow("convex-ci.yml");

  assert.ok("pull_request" in workflow.on);
  assert.equal(workflow.on.pull_request?.paths, undefined);
  assert.deepEqual(workflow.on.push.paths, convexPaths);
});

test("the nightly UI suite runs only on schedule or manual dispatch, never as a PR check", async () => {
  const workflow = await readWorkflow("ios-ui-nightly.yml");

  assert.deepEqual(Object.keys(workflow.on).sort(), ["schedule", "workflow_dispatch"]);
  assert.equal(workflow.on.schedule.length, 1);
  assert.match(workflow.on.schedule[0].cron, /^\d+ \d+ \* \* \*$/);
  assert.equal(workflow.on.workflow_dispatch, null);
});

test("the nightly UI suite runs the full target in three serial shards with the smoke job's setup", async () => {
  const nightly = await readWorkflow("ios-ui-nightly.yml");
  const appCI = await readWorkflow("app-ci.yml");
  const job = nightly.jobs["ios-ui-shard"];
  const smoke = appCI.jobs["ios-tests"];
  const stepNamed = (steps, name) => steps.find((step) => step.name === name);

  assert.equal(job["runs-on"], "macos-26");
  assert.equal(job["timeout-minutes"], 195);
  assert.deepEqual(job.strategy, { "fail-fast": false, matrix: { shard: [1, 2, 3] } });
  assert.equal(job.env.IOS_TEST_DESTINATION, smoke.env.IOS_TEST_DESTINATION);
  for (const name of ["Check out repository", "Select Xcode 26.5", "Show Xcode and simulator environment"]) {
    assert.deepEqual(stepNamed(job.steps, name), stepNamed(smoke.steps, name));
  }

  const testIndex = job.steps.findIndex((step) => step.run?.includes("xcodebuild test"));
  const testRun = job.steps[testIndex].run;
  assert.match(testRun, /selection="\$\(python3 ci_scripts\/ui_test_shard\.py "\$\{SHARD\}" "\$\{SHARD_COUNT\}"\)"/);
  assert.match(testRun, /"\$\{tests\[@\]\}"/);
  assert.match(testRun, /-parallel-testing-enabled NO/);
  assert.match(testRun, /-test-timeouts-enabled YES/);
  for (const flag of ["default", "maximum"]) {
    const matches = [...testRun.matchAll(new RegExp(`-${flag}-test-execution-time-allowance\\s+(\\d+)`, "g"))];
    assert.equal(matches.length, 1, `set -${flag}-test-execution-time-allowance exactly once`);
    const seconds = Number(matches[0][1]);
    // XCTest rounds the allowance up to whole minutes.
    assert.ok(seconds >= 1800 && seconds % 60 === 0, `${flag} allowance ${seconds} s`);
    assert.ok(seconds * 6 <= job.steps[testIndex]["timeout-minutes"] * 60);
  }
  assert.match(testRun, /-maximum-concurrent-test-simulator-destinations 1\b/);
  assert.doesNotMatch(testRun, /-parallel-testing-enabled YES|-parallel-testing-worker-count/);
  assert.equal(job.steps[testIndex]["timeout-minutes"], 180);
  assert.ok(job.steps[testIndex]["timeout-minutes"] < job["timeout-minutes"]);

  for (const flag of ["-retry-tests-on-failure", "-test-iterations 2"]) {
    assert.ok(testRun.includes(flag), `ios-ui-full must pass ${flag}`);
  }
  const bundleStep = job.steps[testIndex + 1];
  assert.equal(bundleStep.id, "bundle");
  assert.equal(bundleStep.if, "${{ !cancelled() }}");
  assert.match(bundleStep.run, /readable=true/);
  assert.match(bundleStep.run, /readable=false/);
  const retriedStep = job.steps[testIndex + 2];
  assert.match(retriedStep.run, /ci_scripts\/report_retried_tests\.py/);

  const countStep = stepNamed(job.steps, "Report executed UI test count");
  assert.match(countStep.run, /xcresulttool get test-results summary/);
  assert.match(countStep.run, /totalTestCount/);

  const failedStep = job.steps.find((step) => step.id === "failed");
  const failedCommand = failedStep.run.replace(/\\\n\s*/g, " ");
  assert.match(
    failedCommand,
    /ci_scripts\/report_failed_tests\.py\s+"\$\{RUNNER_TEMP\}\/BarosUIFull\.xcresult"\s+"\$\{RUNNER_TEMP\}\/BarosUIFull\.log"/,
  );
  assert.equal(failedStep.if, "${{ !cancelled() }}", "failed names must be collected after any failure");
  assert.match(failedStep.run, /echo "names-\$\{SHARD\}<<FAILED_TESTS_EOF"/);
  for (const shard of job.strategy.matrix.shard) {
    assert.equal(job.outputs[`failed-${shard}`], `\${{ steps.failed.outputs.names-${shard} }}`);
  }

  for (const step of [retriedStep, countStep]) {
    assert.equal(
      step.if,
      "${{ !cancelled() && steps.bundle.outputs.readable == 'true' }}",
      `${step.name} must run after test failures whenever the result bundle is readable`,
    );
  }

  const upload = stepNamed(job.steps, "Upload UI suite failure diagnostics");
  assert.equal(upload.if, "failure()");
  assertPinnedAction(upload.uses, "actions/upload-artifact");
  assert.match(upload.with.path, /BarosUIFull\.xcresult/);
  assert.match(upload.with.path, /BarosUIFull\.log/);
});

test("the nightly shards run every UI test exactly once", async () => {
  const script = fileURLToPath(new URL("ci_scripts/ui_test_shard.py", repositoryRoot));
  const shards = [1, 2, 3].map((shard) => {
    const result = spawnSync("python3", [script, String(shard), "3"], { encoding: "utf8" });
    assert.equal(result.status, 0, result.stderr);
    return result.stdout.trim().split("\n");
  });
  const named = (flags, flag) => flags.filter((value) => value.startsWith(flag)).map((value) => value.slice(flag.length));

  const listed = [...named(shards[0], "-only-testing:"), ...named(shards[1], "-only-testing:")];
  assert.equal(new Set(listed).size, listed.length, "a test is in two shards");
  assert.ok(listed.every((test) => /^BarosUITests\/\w+\/test\w+$/.test(test)));

  // The last shard runs the target minus exactly what the others ran, so no test can be dropped.
  assert.deepEqual(named(shards[2], "-only-testing:"), ["BarosUITests"]);
  assert.deepEqual(named(shards[2], "-skip-testing:").sort(), listed.sort());
});

test("ios-ui-full reports the shards as one result and lists every failed test", async () => {
  const workflow = await readWorkflow("ios-ui-nightly.yml");
  const job = workflow.jobs["ios-ui-full"];
  assert.equal(job.needs, "ios-ui-shard");
  assert.equal(
    job.if,
    "${{ !cancelled() && (needs.ios-ui-shard.result == 'success' || needs.ios-ui-shard.result == 'failure') }}",
  );
  assert.equal(job.outputs["failed-tests"], "${{ steps.failed.outputs.names }}");
  for (const shard of workflow.jobs["ios-ui-shard"].strategy.matrix.shard) {
    assert.ok(job.steps[0].env.FAILED_TESTS.includes(`needs.ios-ui-shard.outputs.failed-${shard} `));
  }

  const directory = await mkdtemp(join(tmpdir(), "nightly-shards-"));
  try {
    const output = join(directory, "output");
    for (const [result, failedTests, status, names] of [
      ["success", "\n\n\n", 0, ""],
      ["failure", "A/testOne()\n\nB/testTwo()\n", 1, "A/testOne()\nB/testTwo()"],
    ]) {
      await writeFile(output, "");
      const run = spawnSync("bash", ["-e", "-c", job.steps[0].run], {
        encoding: "utf8",
        env: { ...process.env, RESULT: result, FAILED_TESTS: failedTests, GITHUB_OUTPUT: output },
      });
      assert.equal(run.status, status, run.stderr);
      assert.equal(await readFile(output, "utf8"), `names<<FAILED_TESTS_EOF\n${names}\nFAILED_TESTS_EOF\n`);
    }
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
});

test("the nightly tracking issue uses minimal permissions and only follows main", async () => {
  const workflow = await readWorkflow("ios-ui-nightly.yml");
  const tracker = workflow.jobs["track-nightly-result"];

  assert.deepEqual(Object.keys(workflow.jobs).sort(), [
    "ios-ui-full",
    "ios-ui-shard",
    "main-changes",
    "track-nightly-result",
  ]);
  assert.deepEqual(workflow.permissions, { contents: "read" });
  assert.equal(workflow.jobs["ios-ui-full"].permissions, undefined);
  assert.deepEqual(tracker.permissions, { issues: "write" });
  assert.equal(tracker.needs, "ios-ui-full");
  assert.match(tracker.if, /^\$\{\{ always\(\) && github\.ref == 'refs\/heads\/main' && /);
  assert.equal(tracker.env.GH_TOKEN, "${{ github.token }}");
  assert.equal(tracker.env.FAILED_TESTS, "${{ needs.ios-ui-full.outputs.failed-tests }}");
  assert.equal(tracker.steps.some((step) => step.uses?.startsWith("actions/checkout")), false);

  const script = tracker.steps[0].run;
  assert.match(script, /gh issue close/);
  assert.match(script, /gh issue comment/);
  assert.match(script, /gh issue create/);
  assert.match(script, /RUN_URL/);
});

test("the nightly gate runs on ubuntu before the macOS job and fails open", async () => {
  const workflow = await readWorkflow("ios-ui-nightly.yml");
  const gate = workflow.jobs["main-changes"];
  const suite = workflow.jobs["ios-ui-full"];
  const shards = workflow.jobs["ios-ui-shard"];

  assert.equal(gate["runs-on"], "ubuntu-latest");
  assert.deepEqual(gate.permissions, { actions: "read", checks: "read", contents: "read" });
  assert.equal(gate.outputs.run, "${{ steps.decide.outputs.run }}");
  assert.equal(gate.env.EVENT_NAME, "${{ github.event_name }}");
  assert.equal(gate.env.HEAD_SHA, "${{ github.sha }}");
  assert.equal(gate.env.RUN_ATTEMPT, "${{ github.run_attempt }}");
  assert.equal(gate.env.GH_REPO, "${{ github.repository }}");
  // The gate finds earlier runs by this check-run name; renaming the job would silently stop skips.
  assert.equal(suite.name, "ios-ui-full");
  assert.equal(shards.needs, "main-changes");
  assert.equal(
    shards.if,
    "${{ !cancelled() && (needs.main-changes.result != 'success' || needs.main-changes.outputs.run == 'true') }}",
  );
});

async function runNightlyGate({ eventName, headSha, runAttempt = "1", checkRuns = [], ghExitCode = 0 }) {
  const workflow = await readWorkflow("ios-ui-nightly.yml");
  const script = workflow.jobs["main-changes"].steps.find((step) => step.id === "decide").run;
  const directory = await mkdtemp(join(tmpdir(), "nightly-gate-"));

  try {
    // The fake gh runs the step's own --jq filter over canned check-run JSON, so the filter is tested too.
    const fakeGh = join(directory, "gh");
    await writeFile(
      fakeGh,
      [
        "#!/usr/bin/env bash",
        `printf '%s\\n' "$*" >> "${directory}/gh-calls"`,
        '[[ "$FAKE_GH_EXIT" == 0 ]] || exit "$FAKE_GH_EXIT"',
        'while [[ $# -gt 0 && "$1" != --jq ]]; do shift; done',
        `printf '%s' "$FAKE_GH_JSON" | jq -r "$2"`,
        "",
      ].join("\n"),
    );
    await chmod(fakeGh, 0o755);
    for (const file of ["output", "summary", "gh-calls"]) {
      await writeFile(join(directory, file), "");
    }

    const result = spawnSync("bash", ["-e", "-c", script], {
      encoding: "utf8",
      env: {
        ...process.env,
        PATH: `${directory}:${process.env.PATH}`,
        EVENT_NAME: eventName,
        HEAD_SHA: headSha,
        RUN_ATTEMPT: runAttempt,
        GH_REPO: "owner/repo",
        FAKE_GH_JSON: JSON.stringify({
          total_count: checkRuns.length,
          check_runs: checkRuns.map((conclusion) => ({ name: "ios-ui-full", status: "completed", conclusion })),
        }),
        FAKE_GH_EXIT: String(ghExitCode),
        GITHUB_OUTPUT: join(directory, "output"),
        GITHUB_STEP_SUMMARY: join(directory, "summary"),
      },
    });
    assert.equal(result.status, 0, result.stderr);

    return {
      output: await readFile(join(directory, "output"), "utf8"),
      ghCalls: await readFile(join(directory, "gh-calls"), "utf8"),
    };
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
}

test("manual dispatch and re-runs always run the nightly suite without reading check runs", async () => {
  const dispatch = await runNightlyGate({
    eventName: "workflow_dispatch",
    headSha: "abc123",
    checkRuns: ["success"],
  });
  assert.equal(dispatch.output, "run=true\n");
  assert.equal(dispatch.ghCalls, "");

  // Re-running a failed scheduled run leaves attempt 1's "failure" check run on the commit.
  const rerun = await runNightlyGate({
    eventName: "schedule",
    headSha: "abc123",
    runAttempt: "2",
    checkRuns: ["failure"],
  });
  assert.equal(rerun.output, "run=true\n");
  assert.equal(rerun.ghCalls, "");
});

test("a scheduled run skips only when an ios-ui-full job already ran the suite on main's commit", async () => {
  for (const conclusion of ["success", "failure", "timed_out"]) {
    const tested = await runNightlyGate({ eventName: "schedule", headSha: "abc123", checkRuns: ["skipped", conclusion] });
    assert.equal(tested.output, "run=false\n", `an earlier ${conclusion} job ran the suite`);
    assert.match(
      tested.ghCalls,
      /^api repos\/owner\/repo\/commits\/abc123\/check-runs\?check_name=ios-ui-full&filter=all&per_page=100 --jq /,
    );
  }

  // A job no runner picked up is cancelled while its run ends as "failure", and a gated-off job is
  // skipped while its run ends as "success". Neither ran the tests, so the next night must.
  const neverTested = await runNightlyGate({ eventName: "schedule", headSha: "abc123", checkRuns: ["cancelled", "skipped"] });
  assert.equal(neverTested.output, "run=true\n");

  const firstRun = await runNightlyGate({ eventName: "schedule", headSha: "abc123", checkRuns: [] });
  assert.equal(firstRun.output, "run=true\n");

  const apiFailure = await runNightlyGate({
    eventName: "schedule",
    headSha: "abc123",
    checkRuns: ["success"],
    ghExitCode: 1,
  });
  assert.equal(apiFailure.output, "run=true\n");
});

test("a scheduled run skips commits that leave the app unchanged since the suite last passed", async () => {
  const workflow = await readWorkflow("ios-ui-nightly.yml");
  const script = workflow.jobs["main-changes"].steps.find((step) => step.id === "decide").run;

  // Every app path the PR checks watch, apart from files the UI suite doesn't build or read.
  const gatePaths = script.match(/app_paths=\(([\s\S]*?)\)/)[1].trim().split(/\s+/);
  const notInSuite = ["LiftingLog.xcodeproj", "convex/auth.config.ts", "convex/syncSim/merge-vectors.json"];
  assert.deepEqual(
    [...gatePaths].sort(),
    appPaths
      .map((path) => path.replace("/**", "").replace("app-ci.yml", "ios-ui-nightly.yml"))
      .filter((path) => !notInSuite.includes(path))
      .sort(),
  );

  const directory = await mkdtemp(join(tmpdir(), "nightly-unchanged-"));
  const bin = await mkdtemp(join(tmpdir(), "nightly-unchanged-bin-"));
  const git = (...args) => {
    const result = spawnSync("git", ["-c", "user.name=t", "-c", "user.email=t@example.com", ...args], {
      cwd: directory,
      encoding: "utf8",
    });
    assert.equal(result.status, 0, result.stderr);
    return result.stdout.trim();
  };
  try {
    git("init", "--quiet");
    const commit = async (file) => {
      await writeFile(join(directory, file), String(Math.random()));
      git("add", file);
      git("commit", "--quiet", "-m", file);
      return git("rev-parse", "HEAD");
    };
    const older = await commit("Config");
    const tested = await commit("Config");
    const docsOnly = await commit("README.md");
    const appChange = await commit("Config");

    await writeFile(
      join(bin, "gh"),
      [
        "#!/usr/bin/env bash",
        'case "$2" in',
        '  */workflows/*) key=runs ;;',
        '  *) key="${2#repos/owner/repo/commits/}"; key="${key%%/*}" ;;',
        "esac",
        `jq --arg key "$key" '.[$key] // {check_runs: []}' <<< "$FAKE_GH" | jq -r "$4"`,
        "",
      ].join("\n"),
    );
    await chmod(join(bin, "gh"), 0o755);

    const gate = async (headSha, results) => {
      const output = join(bin, "output");
      await writeFile(output, "");
      const fake = { runs: { workflow_runs: results.map(([sha]) => ({ head_sha: sha })) } };
      for (const [sha, ...conclusions] of results) {
        fake[sha] = { check_runs: conclusions.map((conclusion) => ({ conclusion })) };
      }
      const result = spawnSync("bash", ["-e", "-c", script], {
        cwd: directory,
        encoding: "utf8",
        env: {
          ...process.env,
          PATH: `${bin}:${process.env.PATH}`,
          EVENT_NAME: "schedule",
          RUN_ATTEMPT: "1",
          HEAD_SHA: headSha,
          GH_REPO: "owner/repo",
          FAKE_GH: JSON.stringify(fake),
          GITHUB_OUTPUT: output,
          GITHUB_STEP_SUMMARY: join(bin, "summary"),
        },
      });
      assert.equal(result.status, 0, result.stderr);
      return readFile(output, "utf8");
    };

    assert.equal(await gate(docsOnly, [[tested, "success"]]), "run=false\n");
    assert.equal(await gate(docsOnly, [[docsOnly, "skipped"], [tested, "success"]]), "run=false\n");
    assert.equal(await gate(appChange, [[tested, "success"]]), "run=true\n");
    assert.equal(await gate(docsOnly, [[tested, "failure"]]), "run=true\n");
    assert.equal(await gate(docsOnly, [[tested, "success", "failure"]]), "run=true\n");
    // A newer failure must not be hidden by an older pass.
    assert.equal(await gate(docsOnly, [[tested, "failure"], [older, "success"]]), "run=true\n");
    assert.equal(await gate(docsOnly, []), "run=true\n");
  } finally {
    await rm(directory, { recursive: true, force: true });
    await rm(bin, { recursive: true, force: true });
  }
});

test("the Convex backup never publishes the export and only follows production", async () => {
  const workflow = await readWorkflow("convex-backup.yml");
  const { backup, "track-backup-result": tracker } = workflow.jobs;

  // A pull request must never reach the production key or the bucket.
  assert.deepEqual(Object.keys(workflow.on).sort(), ["schedule", "workflow_dispatch"]);
  assert.deepEqual(workflow.permissions, { contents: "read" });
  assert.equal(backup.environment, "convex-backup");
  assert.equal(backup.permissions, undefined);

  // The repo is public, so an artifact or cache would hand out every user's workouts.
  assert.deepEqual(
    backup.steps.filter((step) => step.uses).map((step) => step.uses.split("@")[0]),
    ["actions/checkout", "pnpm/action-setup", "actions/setup-node"],
  );

  const runs = backup.steps.map((step) => step.run ?? "");
  const exported = runs.findIndex((run) => run.includes("convex export"));
  const checked = runs.findIndex((run) => run.includes("scripts/verify-convex-backup.mjs"));
  const stored = runs.findIndex((run) => run.includes("aws s3 cp"));
  assert.ok(0 <= exported && exported < checked && checked < stored, "check the export before storing it");
  assert.match(runs[exported], /"prod:sensible-reindeer-16\|"\*/);

  // A cancelled run made no backup, so the tracker runs after every outcome.
  assert.equal(tracker.needs, "backup");
  assert.equal(tracker.if, "${{ always() && github.ref == 'refs/heads/main' }}");
  assert.deepEqual(tracker.permissions, { issues: "write" });
});

test("a night without a Convex backup reuses the backup's own tracking issue", async () => {
  const backup = await readWorkflow("convex-backup.yml");
  const check = await readWorkflow("convex-backup-check.yml");
  const job = check.jobs["check-backup-age"];

  // The same title is what lets the next good backup close the issue.
  assert.equal(job.env.ISSUE_TITLE, backup.jobs["track-backup-result"].env.ISSUE_TITLE);
  assert.deepEqual(check.permissions, { actions: "read", issues: "write" });
  assert.equal(job.environment, undefined);
  assert.equal(job.if, "${{ github.ref == 'refs/heads/main' }}");
});

test("failed UI test names fall back to the log when the result bundle is unreadable", async () => {
  const directory = await mkdtemp(join(tmpdir(), "failed-tests-"));
  try {
    const log = join(directory, "BarosUIFull.log");
    await writeFile(
      log,
      [
        "Test Case '-[BarosUITests.BarosUITests testStable]' started (Iteration 1 of 2).",
        "Test Case '-[BarosUITests.BarosUITests testStable]' passed (2.000 seconds).",
        "Test Case '-[BarosUITests.BarosUITests testFlaky]' started (Iteration 1 of 2).",
        "Test Case '-[BarosUITests.BarosUITests testFlaky]' failed (3.000 seconds).",
        "Test Case '-[BarosUITests.BarosUITests testFlaky]' started (Iteration 2 of 2).",
        "Test Case '-[BarosUITests.BarosUITests testFlaky]' passed (3.000 seconds).",
        "Test Case '-[BarosUITests.SupersetUITests testBroken]' started (Iteration 1 of 2).",
        "Test Case '-[BarosUITests.SupersetUITests testBroken]' failed (4.000 seconds).",
        "Test Case '-[BarosUITests.SupersetUITests testBroken]' started (Iteration 2 of 2).",
        "Test Case '-[BarosUITests.SupersetUITests testBroken]' failed (4.000 seconds).",
        "Test Case '-[BarosUITests.BarosUITests testHang]' started (Iteration 1 of 2).",
        "Test Case '-[BarosUITests.BarosUITests testHang]' exceeded execution time allowance of 30 minutes. The test may have hung; check Xcode's test report for additional diagnostics.",
        "Restarting after unexpected exit, crash, or test timeout; summary will include totals from previous launches.",
        "Test Case '-[BarosUITests.BarosUITests testSlowOnce]' started (Iteration 1 of 2).",
        "Test Case '-[BarosUITests.BarosUITests testSlowOnce]' exceeded execution time allowance of 30 minutes. The test may have hung; check Xcode's test report for additional diagnostics.",
        "Restarting after unexpected exit, crash, or test timeout; summary will include totals from previous launches.",
        "Test Case '-[BarosUITests.BarosUITests testSlowOnce]' started (Iteration 2 of 2).",
        "Test Case '-[BarosUITests.BarosUITests testSlowOnce]' passed (30.000 seconds).",
        "Test Case '-[BarosUITests.BarosUITests testCrash]' started (Iteration 1 of 2).",
        "Swift/ContiguousArrayBuffer.swift:695: Fatal error: Index out of range",
        "Restarting after unexpected exit, crash, or test timeout; summary will include totals from previous launches.",
        "Test Case '-[BarosUITests.BarosUITests testLost]' started (Iteration 1 of 2).",
        "Test Case '-[BarosUITests.BarosUITests testAfterLost]' started (Iteration 1 of 2).",
        "Test Case '-[BarosUITests.BarosUITests testAfterLost]' passed (1.000 seconds).",
        "Test Case '-[BarosUITests.BarosUITests testCutOff]' started (Iteration 1 of 2).",
        "##[error]The action 'Run full Baros UI test target' has timed out after 240 minutes.",
        "",
      ].join("\n"),
    );

    const script = new URL("ci_scripts/report_failed_tests.py", repositoryRoot);
    const result = spawnSync(
      "python3",
      ["-I", fileURLToPath(script), join(directory, "missing.xcresult"), log],
      { encoding: "utf8", env: { ...process.env, GITHUB_STEP_SUMMARY: "" } },
    );

    assert.equal(result.status, 0, result.stderr);
    assert.equal(
      result.stdout,
      [
        "SupersetUITests/testBroken()",
        "BarosUITests/testHang() (exceeded its execution time allowance)",
        "BarosUITests/testCrash() (crashed or was killed before recording a result)",
        "BarosUITests/testLost() (no result recorded)",
        "BarosUITests/testCutOff() (still running when the log ended)",
        "",
      ].join("\n"),
    );
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
});

test("PR checks run repository code only without a write token", async () => {
  const workflow = await readWorkflow("pr-checks.yml");

  assert.deepEqual(Object.keys(workflow.on), ["pull_request"]);
  assert.deepEqual(workflow.permissions, { contents: "read" });
  assert.deepEqual(Object.keys(workflow.jobs), ["test-hygiene"]);
  assert.equal(workflow.jobs["test-hygiene"].permissions, undefined);

  const checkout = workflow.jobs["test-hygiene"].steps.find((step) =>
    step.uses?.startsWith("actions/checkout@"),
  );
  assert.equal(
    checkout.with["persist-credentials"],
    false,
    "test-hygiene must not keep the checkout token",
  );
});

test("phone builds keep the signing secrets away from pull request code", async () => {
  const appCI = await readWorkflow("app-ci.yml");
  const archive = appCI.jobs["phone-build"];
  assert.deepEqual(archive.needs, ["app-changes", "baros-core-tests", "ios-unit-tests", "ios-ui-smoke"]);
  assert.equal(archive.environment, undefined);
  assert.doesNotMatch(JSON.stringify(appCI), /secrets\./);

  const workflow = await readWorkflow("phone-build.yml");
  assert.deepEqual(workflow.on, { workflow_run: { workflows: ["App CI"], types: ["completed"] } });
  assert.deepEqual(workflow.permissions, {});
  assert.match(workflow.jobs["find-build"].if, /head_repository\.full_name == github\.repository/);
  for (const [name, job] of Object.entries(workflow.jobs)) {
    if (/secrets\./.test(JSON.stringify(job))) {
      assert.equal(job.environment, "testflight", `${name} must use the environment only main can use`);
    }
    for (const step of job.steps) {
      if (step.uses?.startsWith("actions/checkout@")) {
        assert.deepEqual(step.with, { "persist-credentials": false }, `${name} must check out main`);
      }
      // GitHub pastes expressions into scripts as code, and branch names and titles come from the PR.
      assert.doesNotMatch(step.run ?? "", /\$\{\{/, `${name} must pass values through env`);
    }
  }
});

test("a run is retried only when GitHub never gave one of its jobs a Mac", async () => {
  const workflow = await readWorkflow("retry-no-runner.yml");
  const { retry } = workflow.jobs;
  assert.deepEqual(workflow.on, {
    workflow_run: { workflows: ["App CI", "iOS UI Nightly", "Phone Build"], types: ["completed"] },
  });
  assert.deepEqual(workflow.permissions, {});
  assert.deepEqual(retry.permissions, { actions: "write", checks: "read", "pull-requests": "read" });
  assert.match(retry.if, /conclusion == 'failure' && github\.event\.workflow_run\.run_attempt < 6 &&/);
  assert.match(retry.if, /head_repository\.full_name == github\.repository$/);
  assert.equal(retry.steps.length, 1, "the write token must not share a job with other code");
  assert.doesNotMatch(retry.steps[0].run, /\$\{\{/, "branch names must pass through env");

  const bin = await mkdtemp(join(tmpdir(), "retry-no-runner-"));
  try {
    // The fake gh runs the step's own --jq filters over canned JSON, so the filters are tested too.
    await writeFile(
      join(bin, "gh"),
      [
        "#!/usr/bin/env bash",
        'if [[ "$1 $2" == "run rerun" ]]; then echo "$*" >> "$FAKE_RERUNS"; exit; fi',
        'case "$*" in',
        '  */attempts/2/jobs*) json="$FAKE_JOBS" ;;',
        '  */annotations*) json="$FAKE_ANNOTATIONS" ;;',
        '  */workflows/5/runs*) json="$FAKE_RUNS" ;;',
        '  "api repos/owner/repo/actions/runs/7 "*) json="$FAKE_RUN" ;;',
        '  "pr list "*) json="$FAKE_PULLS" ;;',
        "  *) exit 1 ;;",
        "esac",
        'filter=.; while (($#)); do [[ "$1" == --jq ]] && filter="$2"; shift; done',
        `printf '%s' "$json" | jq -r "$filter"`,
        "",
      ].join("\n"),
    );
    await chmod(join(bin, "gh"), 0o755);

    const noRunner = "The job was not acquired by Runner of type hosted even after multiple attempts";
    const run = async ({
      core = "success",
      message = noRunner,
      latest = {},
      pullSha = "abc",
      event = "pull_request",
      current = {},
    }) => {
      const reruns = join(bin, "reruns");
      await writeFile(reruns, "");
      const result = spawnSync("bash", ["-e", "-c", retry.steps[0].run], {
        encoding: "utf8",
        env: {
          ...process.env,
          PATH: `${bin}:${process.env.PATH}`,
          GH_REPO: "owner/repo",
          RUN_ID: "7",
          RUN_ATTEMPT: "2",
          WORKFLOW_ID: "5",
          HEAD_BRANCH: "feature",
          HEAD_SHA: "abc",
          EVENT: event,
          FAKE_PULLS: JSON.stringify(pullSha ? [{ headRefOid: pullSha }] : []),
          FAKE_RERUNS: reruns,
          FAKE_JOBS: JSON.stringify({
            jobs: [
              { id: 1, name: "baros-core-tests", conclusion: core, labels: ["macos-26"], runner_name: "GitHub Actions 1" },
              { id: 2, name: "ios-tests", conclusion: "cancelled", labels: ["macos-26"], runner_name: "" },
              { id: 3, name: "ios-unit-tests", conclusion: "failure", labels: ["ubuntu-latest"], runner_name: "GitHub Actions 2" },
            ],
          }),
          FAKE_ANNOTATIONS: JSON.stringify([{ message: "Queue times may be longer." }, { message }]),
          FAKE_RUNS: JSON.stringify({
            workflow_runs: [{ id: 7, run_attempt: 2, status: "completed", ...latest }],
          }),
          FAKE_RUN: JSON.stringify({ id: 7, run_attempt: 2, status: "completed", ...current }),
          GITHUB_STEP_SUMMARY: join(bin, "summary"),
        },
      });
      assert.equal(result.status, 0, result.stderr);
      return readFile(reruns, "utf8");
    };

    assert.equal(await run({}), "run rerun 7 --failed\n");
    for (const core of ["failure", "timed_out", "cancelled"]) {
      assert.equal(await run({ core }), "", `a Mac job that started and ended as ${core} stays failed`);
    }
    assert.equal(await run({ message: "The operation was canceled." }), "", "the job had a runner");
    assert.equal(await run({ latest: { id: 8 } }), "", "a retry must not cancel a newer run");
    assert.equal(
      await run({ latest: { run_attempt: 3, status: "in_progress" } }),
      "",
      "someone already re-ran it by hand",
    );
    assert.equal(await run({ pullSha: null }), "", "the pull request is closed");

    // A phone build's own first job checks the pull request, so the whole run starts again.
    const upload = { event: "workflow_run", latest: { id: 8 }, pullSha: null };
    assert.equal(await run(upload), "run rerun 7\n", "another pull request's upload doesn't replace this one");
    assert.equal(await run({ ...upload, core: "failure" }), "", "an upload that started on a Mac stays failed");
    assert.equal(
      await run({ ...upload, current: { run_attempt: 3, status: "in_progress" } }),
      "",
      "someone already re-ran the upload by hand",
    );
  } finally {
    await rm(bin, { recursive: true, force: true });
  }
});

test("check-changed.sh selects the same paths as the CI workflows", async () => {
  const script = await readFile(new URL("scripts/check-changed.sh", repositoryRoot), "utf8");
  const pattern = (name) => {
    const match = script.match(new RegExp(`^${name}='([^']+)'$`, "m"));
    assert.notEqual(match, null, `check-changed.sh must define ${name}`);
    return new RegExp(match[1]);
  };
  const sample = (glob) => glob.replace(/\/\*\*$/, "/Example.swift");

  for (const [name, paths] of [
    ["app_paths", appPaths],
    ["convex_paths", convexPaths],
    ["support_paths", supportSitePaths],
  ]) {
    const selects = pattern(name);
    for (const path of paths) {
      assert.match(sample(path), selects, `${name} misses ${path}`);
    }
  }
});

test("every workflow action is pinned to a full commit SHA", async () => {
  const dir = new URL(".github/workflows/", repositoryRoot);
  const files = (await readdir(dir)).filter((name) => /\.ya?ml$/.test(name)).sort();
  assert.ok(files.length > 0, "expected at least one workflow file");

  for (const file of files) {
    const workflow = await readWorkflow(file);
    for (const [jobName, job] of Object.entries(workflow.jobs ?? {})) {
      if (job.uses !== undefined) {
        assert.match(
          job.uses,
          /^[^@\s]+@[0-9a-f]{40}$/,
          `${file} (${jobName}) must pin ${job.uses} to a full 40-character commit SHA`,
        );
      }
      for (const step of job.steps ?? []) {
        if (step.uses !== undefined) {
          assert.match(
            step.uses,
            /^[^@\s]+@[0-9a-f]{40}$/,
            `${file} (${jobName}) must pin ${step.uses} to a full 40-character commit SHA`,
          );
        }
      }
    }
  }
});
