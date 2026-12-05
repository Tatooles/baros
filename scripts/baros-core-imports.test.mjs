import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { test } from "node:test";

import { RULE, checkBarosCoreImports, importFindings } from "./checks/baros-core-imports.mjs";

const root = execFileSync("git", ["rev-parse", "--show-toplevel"], { encoding: "utf8" }).trim();
const placed = "BarosCore/Sources/BarosCore/Features/Workout/RestTimerCoordinator.swift";

test("app frameworks fail in BarosCore sources, including a qualified or attributed import", () => {
  const source = [
    "import Foundation",
    "import SwiftData",
    "import SwiftUI",
    "import struct StoreKit.Transaction",
    "@testable import ClerkKit",
    "import ClerkKitUI",
    "import ConvexMobile",
    "import Sentry",
    "import UIKit",
    "import ActivityKit",
    "import Clerk",
    "// import SwiftUI",
    'let note = "import SwiftUI"',
    "let kept = 1 // was import UIKit",
  ].join("\n");

  assert.deepEqual(
    importFindings(placed, source).map((finding) => [finding.line, finding.rule, finding.message.includes("can't import")]),
    [
      [3, RULE, true],
      [4, RULE, true],
      [5, RULE, true],
      [6, RULE, true],
      [7, RULE, true],
      [8, RULE, true],
      [9, RULE, true],
      [10, RULE, true],
      [11, RULE, true],
    ],
  );
});

test("the rest timer's SwiftUI import fails once that file sits in BarosCore", () => {
  // cd9d046 moved this file into the package. Before the move it imported SwiftUI,
  // which `swift test` on macOS would still compile.
  const source = execFileSync(
    "git",
    ["show", "cd9d046~1:Baros/Features/Workout/RestTimerCoordinator.swift"],
    { cwd: root, encoding: "utf8" },
  );

  const findings = importFindings(placed, source);
  assert.deepEqual(
    findings.map((finding) => [finding.line, finding.rule]),
    [[4, RULE]],
  );
  assert.match(findings[0].message, /can't import SwiftUI/);
});

test("BarosCore sources on this branch import none of the app frameworks", () => {
  assert.deepEqual(checkBarosCoreImports(root), []);
});
