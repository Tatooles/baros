// Test UserDefaults suites share one preferences store across every `swift test`
// process on the Mac. A fixed suite name collides between worktrees.

import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

const TEST_ROOTS = ["BarosTests", "BarosUITests", "BarosCore/Tests"];
const TEST_DIR = /^(BarosTests|BarosUITests|BarosCore\/Tests)\//;

export const RULE = "test-userdefaults-suite";

const MESSAGE =
  "Name this UserDefaults suite with `UUID().uuidString`, for example `\"\\(type(of: self)).\\(UUID().uuidString)\"`. " +
  "A fixed suite name is one preferences store shared by every `swift test` process on the Mac, so parallel worktrees read and write each other's settings.";

function stripComment(line) {
  let out = "";
  let inString = false;
  for (let index = 0; index < line.length; index++) {
    const char = line[index];
    if (inString) {
      out += char;
      if (char === "\\") {
        index += 1;
        if (index < line.length) out += line[index];
      } else if (char === '"') inString = false;
      continue;
    }
    if (char === '"') {
      inString = true;
      out += char;
      continue;
    }
    if (char === "/" && line[index + 1] === "/") break;
    out += char;
  }
  return out;
}

function maskStrings(text) {
  return text.replace(/"(?:[^"\\]|\\.)*"/g, (match) => `"${" ".repeat(Math.max(0, match.length - 2))}"`);
}

/** The `suiteName:` argument of the UserDefaults call that starts on this line. */
function suiteArgument(lines, start) {
  let collected = "";
  let seen = false;
  let depth = 0;
  let inString = false;
  for (let lineIndex = start; lineIndex < Math.min(lines.length, start + 6); lineIndex++) {
    let text = stripComment(lines[lineIndex]);
    if (!seen) {
      const match = text.match(/UserDefaults\s*\(\s*suiteName\s*:/);
      if (!match) return null;
      text = text.slice(match.index + match[0].length);
      seen = true;
    }
    for (let index = 0; index < text.length; index++) {
      const char = text[index];
      if (inString) {
        collected += char;
        if (char === "\\") {
          index += 1;
          if (index < text.length) collected += text[index];
        } else if (char === '"') inString = false;
        continue;
      }
      if (char === '"') {
        inString = true;
        collected += char;
        continue;
      }
      if (char === "(") {
        depth += 1;
        collected += char;
        continue;
      }
      if (char === ")") {
        if (depth === 0) return collected.trim();
        depth -= 1;
        collected += char;
        continue;
      }
      collected += char;
    }
    collected += " ";
  }
  return collected.trim() || null;
}

function identifiers(expr) {
  const masked = maskStrings(expr);
  const outside = [...masked.matchAll(/\b[A-Za-z_][A-Za-z0-9_]*\b/g)].map((match) => match[0]);
  // `\(name)` is code, even though it sits between the string's quotes.
  const interpolated = [...expr.matchAll(/\\\(\s*([A-Za-z_][A-Za-z0-9_]*)/g)].map((match) => match[1]);
  return [...outside, ...interpolated].filter((name) => !["true", "false", "nil", "self"].includes(name));
}

/** The nearest assignment of `name` above `fromIndex`, skipping `= nil`. */
function definingRHS(lines, fromIndex, name) {
  const pattern = new RegExp(`\\b${name}\\s*=(?!=)\\s*(.*)$`);
  for (let index = fromIndex; index >= 0; index--) {
    const match = stripComment(lines[index]).match(pattern);
    if (!match) continue;
    const rhs = match[1].trim();
    if (rhs === "nil" || rhs.startsWith("nil")) continue;
    return rhs;
  }
  return null;
}

function isUnique(expr, lines, lineIndex) {
  if (expr.includes("UUID()")) return true;
  return identifiers(expr).some((name) => {
    const rhs = definingRHS(lines, lineIndex, name);
    if (rhs == null) return false;
    if (rhs.includes("UUID()")) return true;
    return identifiers(rhs).some((inner) => (definingRHS(lines, lineIndex, inner) ?? "").includes("UUID()"));
  });
}

/** Findings in one Swift test file. `path` is repo-relative. */
export function userDefaultsFindings(path, source) {
  if (!TEST_DIR.test(path) || !path.endsWith(".swift")) return [];
  const lines = source.split("\n");
  const findings = [];
  for (let index = 0; index < lines.length; index++) {
    if (!/UserDefaults\s*\(\s*suiteName\s*:/.test(maskStrings(stripComment(lines[index])))) continue;
    const arg = suiteArgument(lines, index);
    if (arg == null || isUnique(arg, lines, index)) continue;
    findings.push({ path, line: index + 1, rule: RULE, message: MESSAGE });
  }
  return findings;
}

/** Every test target. A missing directory means that target has nothing to check. */
export function checkTestUserDefaultsSuites(root) {
  const findings = [];
  for (const dir of TEST_ROOTS) {
    let entries;
    try {
      entries = readdirSync(join(root, dir), { recursive: true });
    } catch {
      continue;
    }
    for (const entry of entries) {
      const name = entry.toString();
      if (!name.endsWith(".swift")) continue;
      const path = join(dir, name);
      findings.push(...userDefaultsFindings(path, readFileSync(join(root, path), "utf8")));
    }
  }
  return findings;
}
