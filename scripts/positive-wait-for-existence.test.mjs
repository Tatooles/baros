import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { test } from "node:test";

import { RULE, checkPositiveWaits, positiveWaitFindings } from "./checks/positive-wait-for-existence.mjs";

const root = execFileSync("git", ["rev-parse", "--show-toplevel"], { encoding: "utf8" }).trim();

function show(spec) {
  return execFileSync("git", ["show", spec], { cwd: root, encoding: "utf8" });
}

test("a positive waitForExistence fails and an absence check does not", () => {
  const source = [
    "XCTAssertTrue(rating.waitForExistence(timeout: 3))",
    "XCTAssertFalse(badge.waitForExistence(timeout: 2))",
    "XCTAssertFalse(",
    '    app.descendants(matching: .any)["Banner"]',
    "        .waitForExistence(timeout: 2)",
    ")",
    "guard grabber.waitForExistence(timeout: 3) else { break }",
    'if button.waitForExistence(timeout: 4) { return }',
    "// XCTAssertTrue(old.waitForExistence(timeout: 1))",
    'let note = "waitForExistence(timeout: 1)"',
    "element.waitToExist(timeout: 3)",
  ].join("\n");

  assert.deepEqual(
    positiveWaitFindings("BarosUITests/Example.swift", source).map((finding) => [finding.line, finding.rule]),
    [
      [1, RULE],
      [7, RULE],
      [8, RULE],
    ],
  );
});

test("the UI suite's positive waits fail on the commit that replaced them", () => {
  // d6e0c9c replaced these with waitToExist. Each XCTest waiter cost about a
  // second even when the element was already on screen.
  const source = show("d6e0c9c^:BarosUITests/BarosUITests.swift");
  const findings = positiveWaitFindings("BarosUITests/BarosUITests.swift", source);
  const lines = new Set(findings.map((finding) => finding.line));

  assert.equal(findings.every((finding) => finding.rule === RULE), true);
  assert.equal(lines.has(24), true);
  assert.equal(lines.has(193), true);
  assert.ok(findings.length > 20);
});

test("UI tests on this branch keep waitForExistence inside XCTAssertFalse only", () => {
  assert.deepEqual(checkPositiveWaits(root), []);
});
