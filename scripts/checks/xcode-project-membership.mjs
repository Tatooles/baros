// A Swift file under an app or test directory has to be a member of the Xcode
// project. project.yml compiles whole directories, but CI builds the committed
// project, so a file added without `xcodegen generate` never compiles.

import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

const SOURCE_ROOTS = ["Baros", "BarosLiveActivity", "BarosTests", "BarosUITests"];
const PROJECT = "Baros.xcodeproj/project.pbxproj";

export const RULE = "xcode-project-membership";

function message(file) {
  return (
    `${file} is not a member of the Xcode project, so no target compiles it. ` +
    "Run `xcodegen generate` and commit the project."
  );
}

function basename(file) {
  return file.split("/").pop();
}

/** How many times each file's basename is a `path =` entry. */
export function projectPathCounts(projectText) {
  const counts = new Map();
  for (const match of projectText.matchAll(/path = ("?)([^";\n]+)\1;/g)) {
    const base = basename(match[2]);
    counts.set(base, (counts.get(base) ?? 0) + 1);
  }
  return counts;
}

/**
 * `files` are repo-relative Swift paths that must be compiled.
 * A basename that the project lists fewer times than it occurs on disk is missing.
 */
export function missingProjectFiles(files, projectText) {
  const counts = projectPathCounts(projectText);
  const needed = new Map();
  for (const file of files) {
    const base = basename(file);
    needed.set(base, (needed.get(base) ?? 0) + 1);
  }
  const findings = [];
  for (const file of files) {
    const base = basename(file);
    if ((counts.get(base) ?? 0) >= needed.get(base)) continue;
    findings.push({ path: file, line: 1, rule: RULE, message: message(file) });
  }
  return findings;
}

function swiftFiles(root) {
  const files = [];
  for (const dir of SOURCE_ROOTS) {
    let entries;
    try {
      entries = readdirSync(join(root, dir), { recursive: true });
    } catch {
      continue;
    }
    for (const entry of entries) {
      const name = entry.toString();
      if (!name.endsWith(".swift")) continue;
      files.push(join(dir, name));
    }
  }
  return files;
}

/** Swift files under the app and test directories against Baros.xcodeproj. */
export function checkXcodeProjectMembership(root) {
  let projectText;
  try {
    projectText = readFileSync(join(root, PROJECT), "utf8");
  } catch {
    return [];
  }
  return missingProjectFiles(swiftFiles(root), projectText);
}
