// A BarosCore @Model `isDeleted` has to be public. Outside the package an internal
// one is invisible, and the call compiles as SwiftData's PersistentModel.isDeleted,
// which stays false for a tombstoned record.

import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

const SOURCE_ROOT = "BarosCore/Sources";

export const RULE = "model-isdeleted-public";

const MESSAGE =
  "Make `isDeleted` public (`public var isDeleted`, true when `deletedAt != nil`). " +
  "Outside BarosCore an internal `isDeleted` is hidden, so the call compiles as SwiftData's PersistentModel.isDeleted, which stays false for a tombstoned record. " +
  "Deleted exercises stayed in the library that way (#419).";

function codeOf(line) {
  return line.replace(/"(?:[^"\\]|\\.)*"/g, '""').replace(/\/\/.*$/, "");
}

function classBody(lines, start) {
  let depth = 0;
  let started = false;
  const indexes = [];
  for (let index = start; index < lines.length; index++) {
    for (const char of codeOf(lines[index])) {
      if (char === "{") {
        depth += 1;
        started = true;
      } else if (char === "}") {
        depth -= 1;
      }
    }
    if (started) indexes.push(index);
    if (started && depth <= 0) break;
  }
  return indexes;
}

function modelClasses(lines) {
  const classes = [];
  let armed = false;
  for (let index = 0; index < lines.length; index++) {
    const code = codeOf(lines[index]).trim();
    if (code.startsWith("@Model") || (armed && code.startsWith("@"))) {
      armed = true;
      continue;
    }
    const match = code.match(/^(?:(?:public|open|internal|fileprivate|private|final)\s+)*class\s+(\w+)/);
    if (armed && match) {
      armed = false;
      classes.push({ name: match[1], header: index, body: classBody(lines, index) });
      continue;
    }
    if (code !== "") armed = false;
  }
  return classes;
}

/** Findings in one Swift source. `path` is repo-relative. */
export function modelIsDeletedFindings(path, source) {
  if (!path.endsWith(".swift")) return [];
  const lines = source.split("\n");
  const findings = [];
  for (const model of modelClasses(lines)) {
    const storesDeletedAt = model.body.some((index) => /\bvar\s+deletedAt\b/.test(codeOf(lines[index])));
    if (!storesDeletedAt) continue;
    const declared = model.body.find((index) => /\bvar\s+isDeleted\b/.test(codeOf(lines[index])));
    if (declared !== undefined && /\bpublic\s+var\s+isDeleted\b/.test(codeOf(lines[declared]))) continue;
    findings.push({
      path,
      line: (declared ?? model.header) + 1,
      rule: RULE,
      message: MESSAGE,
    });
  }
  return findings;
}

/** Every @Model under BarosCore/Sources. A missing directory means nothing to check. */
export function checkModelIsDeleted(root) {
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
    findings.push(...modelIsDeletedFindings(path, readFileSync(join(root, path), "utf8")));
  }
  return findings;
}
