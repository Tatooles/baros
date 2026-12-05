// `waitForExistence` first checks about a second after it starts, so a passing
// wait still costs that second. An absence check is the one call that has to
// wait the whole window, and it is written `XCTAssertFalse(...waitForExistence...)`.

import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

const TEST_ROOTS = ["BarosTests", "BarosUITests", "BarosCore/Tests"];
const TEST_DIR = /^(BarosTests|BarosUITests|BarosCore\/Tests)\//;

export const RULE = "positive-wait-for-existence";

const MESSAGE =
  "Use `waitToExist`, `waitToDisappear`, or `waitUntil`. `waitForExistence` first checks about a second later, so a passing wait still costs that second. " +
  "Keep it only inside `XCTAssertFalse`, where the whole timeout is the absence window.";

function codeLine(line) {
  const masked = line.replace(/"(?:[^"\\]|\\.)*"/g, (match) => " ".repeat(match.length));
  const comment = masked.indexOf("//");
  return comment < 0 ? masked : masked.slice(0, comment);
}

function identifierBefore(text, parenIndex) {
  let index = parenIndex - 1;
  while (index >= 0 && /\s/.test(text[index])) index -= 1;
  const end = index;
  while (index >= 0 && /[A-Za-z0-9_]/.test(text[index])) index -= 1;
  return text.slice(index + 1, end + 1);
}

/**
 * The assertion whose parentheses contain `.waitForExistence` on `lineIndex`,
 * or null when the call is not inside `XCTAssertFalse` or `XCTAssertTrue`.
 */
function containingAssertion(lines, lineIndex) {
  const code = lines.map(codeLine);
  const start = code[lineIndex].indexOf("waitForExistence");
  if (start < 0) return null;
  let depth = 0;
  for (let line = lineIndex; line >= 0 && lineIndex - line < 20; line -= 1) {
    const text = code[line];
    const from = line === lineIndex ? start - 1 : text.length - 1;
    for (let index = from; index >= 0; index -= 1) {
      const char = text[index];
      if (char === ")") {
        depth += 1;
        continue;
      }
      if (char !== "(") continue;
      if (depth > 0) {
        depth -= 1;
        continue;
      }
      const name = identifierBefore(text, index);
      if (name === "XCTAssertFalse" || name === "XCTAssertTrue") return name;
    }
  }
  return null;
}

/** Findings in one Swift test file. `path` is repo-relative. */
export function positiveWaitFindings(path, source) {
  if (!TEST_DIR.test(path) || !path.endsWith(".swift")) return [];
  const lines = source.split("\n");
  const findings = [];
  for (let index = 0; index < lines.length; index++) {
    if (!codeLine(lines[index]).includes("waitForExistence")) continue;
    if (containingAssertion(lines, index) === "XCTAssertFalse") continue;
    findings.push({ path, line: index + 1, rule: RULE, message: MESSAGE });
  }
  return findings;
}

/** Every test target. A missing directory means that target has nothing to check. */
export function checkPositiveWaits(root) {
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
      findings.push(...positiveWaitFindings(path, readFileSync(join(root, path), "utf8")));
    }
  }
  return findings;
}
