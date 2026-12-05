// BarosCore/Sources must stay free of app-only frameworks. macOS has SwiftUI
// and StoreKit, so `swift test` stays green when one of them lands in the package.

import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

const SOURCE_ROOT = "BarosCore/Sources";

// Longer Clerk module names come first: alternation returns the first match.
const IMPORT =
  /^(?:(?:public|open|internal|fileprivate|private)\s+|@_exported\s+|@testable\s+)*import\s+(?:(?:class|struct|enum|protocol|func|typealias|let|var)\s+)?(SwiftUI|UIKit|ActivityKit|StoreKit|ClerkKitUI|ClerkKit|Clerk|Sentry|ConvexMobile)\b/;

export const RULE = "baros-core-import";

function message(moduleName) {
  return (
    `BarosCore/Sources can't import ${moduleName}. macOS has these frameworks, so \`swift test\` still passes and the import ships in the iOS app. ` +
    "Keep it in Baros/ and depend on a protocol the app implements, as CurrentOwnerAdapters and ConvexClientFactory do."
  );
}

function codeOf(line) {
  return line
    .replace(/"(?:[^"\\]|\\.)*"/g, '""')
    .replace(/\/\/.*$/, "")
    .replace(/\/\*.*?\*\//g, "")
    .trim();
}

/** Findings for one Swift source. `path` is repo-relative, as the CI annotation prints it. */
export function importFindings(path, source) {
  const findings = [];
  const lines = source.split("\n");
  for (let index = 0; index < lines.length; index++) {
    const match = codeOf(lines[index]).match(IMPORT);
    if (!match) continue;
    findings.push({ path, line: index + 1, rule: RULE, message: message(match[1]) });
  }
  return findings;
}

/** Every Swift file under BarosCore/Sources. Missing directory means nothing to check. */
export function checkBarosCoreImports(root) {
  const base = join(root, SOURCE_ROOT);
  let entries;
  try {
    entries = readdirSync(base, { recursive: true });
  } catch {
    return [];
  }
  const findings = [];
  for (const entry of entries) {
    const name = entry.toString();
    if (!name.endsWith(".swift")) continue;
    const path = join(SOURCE_ROOT, name);
    findings.push(...importFindings(path, readFileSync(join(root, path), "utf8")));
  }
  return findings;
}
