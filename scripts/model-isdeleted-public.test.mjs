import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { test } from "node:test";

import { RULE, checkModelIsDeleted, modelIsDeletedFindings } from "./checks/model-isdeleted-public.mjs";

const root = execFileSync("git", ["rev-parse", "--show-toplevel"], { encoding: "utf8" }).trim();

function show(spec) {
  return execFileSync("git", ["show", spec], { cwd: root, encoding: "utf8" });
}

test("an internal isDeleted fails and a public one, or a model without deletedAt, does not", () => {
  const source = [
    "@Model",
    "final class Tombstone {",
    "    var deletedAt: Date?",
    "    var isDeleted: Bool { deletedAt != nil }",
    "}",
    "@Model",
    "public final class Visible {",
    "    var deletedAt: Date?",
    "    public var isDeleted: Bool { deletedAt != nil }",
    "}",
    "@Model",
    "final class Plain {",
    "    var name: String",
    "}",
    "// @Model",
    "// final class Commented { var deletedAt: Date?; var isDeleted: Bool { false } }",
  ].join("\n");

  const findings = modelIsDeletedFindings("BarosCore/Sources/BarosCore/Models/Example.swift", source);
  assert.deepEqual(
    findings.map((finding) => [finding.line, finding.rule]),
    [[4, RULE]],
  );
  assert.match(findings[0].message, /public var isDeleted/);
  assert.match(findings[0].message, /PersistentModel\.isDeleted/);
});

test("the soft-deleted models #419 found, and the three still internal beside them, fail before that fix", () => {
  // 762f83f made Exercise.isDeleted and LoggedSet.isDeleted public after deleted
  // exercises stayed listed. The same internal property was already on the others.
  const internalLines = {
    "Exercise.swift": 90,
    "LoggedExercise.swift": 72,
    "LoggedSet.swift": 70,
    "UserSettings.swift": 37,
    "WorkoutTemplate.swift": 35,
  };
  for (const [file, line] of Object.entries(internalLines)) {
    const source = show(`762f83f^:BarosCore/Sources/BarosCore/Models/${file}`);
    const findings = modelIsDeletedFindings(`BarosCore/Sources/BarosCore/Models/${file}`, source);
    assert.deepEqual(
      findings.map((finding) => [finding.line, finding.rule]),
      [[line, RULE]],
      file,
    );
  }

  const session = show("762f83f^:BarosCore/Sources/BarosCore/Models/WorkoutSession.swift");
  assert.deepEqual(
    modelIsDeletedFindings("BarosCore/Sources/BarosCore/Models/WorkoutSession.swift", session),
    [],
  );
});

test("every BarosCore model that stores deletedAt publishes isDeleted", () => {
  assert.deepEqual(checkModelIsDeleted(root), []);
});
