import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { test } from "node:test";

import { RULE, checkXcodeProjectMembership, missingProjectFiles } from "./checks/xcode-project-membership.mjs";

const root = execFileSync("git", ["rev-parse", "--show-toplevel"], { encoding: "utf8" }).trim();

function show(spec) {
  return execFileSync("git", ["show", spec], { cwd: root, encoding: "utf8" });
}

test("a Swift file whose basename is not a project path is missing", () => {
  const project = ["path = Kept.swift;", 'path = "Also Kept.swift";', "path = Sources;"].join("\n");
  const findings = missingProjectFiles(
    ["Baros/Kept.swift", "Baros/Also Kept.swift", "Baros/NewSheet.swift"],
    project,
  );
  assert.deepEqual(
    findings.map((finding) => [finding.path, finding.rule]),
    [["Baros/NewSheet.swift", RULE]],
  );
  assert.match(findings[0].message, /xcodegen generate/);
});

test("ReorderExercisesSheet.swift was on disk and out of the project until cac78e6", () => {
  const file = "LiftingLog/Features/Workout/ReorderExercisesSheet.swift";
  const before = show("cac78e6^:LiftingLog.xcodeproj/project.pbxproj");
  const after = show("cac78e6:LiftingLog.xcodeproj/project.pbxproj");

  const missing = missingProjectFiles([file], before);
  assert.deepEqual(
    missing.map((finding) => finding.path),
    [file],
  );
  assert.deepEqual(missingProjectFiles([file], after), []);
});

test("every app and test Swift file is a member of Baros.xcodeproj", () => {
  assert.deepEqual(checkXcodeProjectMembership(root), []);
});
