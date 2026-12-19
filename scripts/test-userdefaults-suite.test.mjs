import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { test } from "node:test";

import { RULE, checkTestUserDefaultsSuites, userDefaultsFindings } from "./checks/test-userdefaults-suite.mjs";

const root = execFileSync("git", ["rev-parse", "--show-toplevel"], { encoding: "utf8" }).trim();

function show(spec) {
  return execFileSync("git", ["show", spec], { cwd: root, encoding: "utf8" });
}

test("a suite is unique when its name or the value it copies calls UUID()", () => {
  const source = [
    'let direct = UserDefaults(suiteName: "Direct.\\(UUID().uuidString)")',
    'let copied = "Copied.\\(UUID().uuidString)"',
    "let fromCopied = UserDefaults(suiteName: copied)!",
    'let id = UUID().uuidString',
    'let fromId = UserDefaults(suiteName: "Named.\\(id)")',
    'let base = "Base.\\(UUID().uuidString)"',
    'let derived = UserDefaults(suiteName: base + ".extra")!',
    'UserDefaults(suiteName: "Fixed")',
    '// UserDefaults(suiteName: "FixedInComment")',
    'let note = "UserDefaults(suiteName: \\"FixedInString\\")"',
  ].join("\n");

  const findings = userDefaultsFindings("BarosCore/Tests/BarosCoreTests/ExampleTests.swift", source);
  assert.deepEqual(
    findings.map((finding) => finding.line),
    [8],
  );
  assert.equal(findings[0].rule, RULE);
  assert.match(findings[0].message, /UUID\(\)\.uuidString/);
});

test("the fixed suite names cd9d046 repaired still fail the check", () => {
  // Before the package move these two tests used one shared suite name.
  // macOS shares preferences across `swift test` processes, so worktrees collided.
  for (const type of ["OnboardingWorkoutPreferencesTests", "RPEPreferenceTests"]) {
    const source = show(`cd9d046~1:BarosTests/${type}.swift`);
    const findings = userDefaultsFindings(`BarosCore/Tests/BarosCoreTests/${type}.swift`, source);
    assert.deepEqual(
      findings.map((finding) => [finding.line, finding.rule]),
      [[9, RULE]],
    );
  }
});

test("test targets on this branch name every UserDefaults suite with UUID()", () => {
  assert.deepEqual(checkTestUserDefaultsSuites(root), []);
});
