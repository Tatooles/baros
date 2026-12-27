#!/usr/bin/env node
// Reads several issues and pull requests in one GitHub request.
//
//   scripts/gh-read.mjs 554 479 567            print each one's title, state, labels, body and comments
//   scripts/gh-read.mjs --json 554 479 567     the same as a JSON array, for jq
//
// `gh issue view` and `gh pr view` make one or more requests per item, so a loop over 17 of them
// takes about ten times as long as this.

import { execFileSync } from "node:child_process";
import { pathToFileURL } from "node:url";

const fields = `
  number title state url body
  author { login }
  milestone { title }
  labels(first: 50) { nodes { name } }
  comments(last: 100) { totalCount nodes { author { login } createdAt body } }`;

export function buildQuery(numbers) {
  const items = numbers.map(
    (number) => `n${number}: issueOrPullRequest(number: ${number}) {
      __typename
      ... on Issue { ${fields} }
      ... on PullRequest { ${fields} headRefName isDraft }
    }`,
  );
  return `query($owner: String!, $name: String!) {
    repository(owner: $owner, name: $name) { ${items.join("\n")} }
  }`;
}

/** The items in the order asked for, and the numbers GitHub had nothing for. */
export function readResponse(response, numbers) {
  const repository = response.data?.repository;
  if (!repository) {
    throw new Error(response.errors?.map((error) => error.message).join("; ") || "GitHub returned no data.");
  }
  // A number that doesn't exist comes back as null with a NOT_FOUND error. Anything else is a failure.
  const failures = (response.errors ?? []).filter((error) => error.type !== "NOT_FOUND");
  if (failures.length > 0) throw new Error(failures.map((error) => error.message).join("; "));

  const items = [];
  const missing = [];
  for (const number of numbers) {
    const item = repository[`n${number}`];
    if (!item) {
      missing.push(number);
      continue;
    }
    const { __typename, labels, comments, author, milestone, ...rest } = item;
    items.push({
      type: __typename === "PullRequest" ? "pr" : "issue",
      ...rest,
      author: author?.login ?? "ghost",
      milestone: milestone?.title ?? null,
      labels: labels.nodes.map((label) => label.name),
      commentCount: comments.totalCount,
      comments: comments.nodes.map((comment) => ({ ...comment, author: comment.author?.login ?? "ghost" })),
    });
  }
  return { items, missing };
}

export function format(item) {
  const facts = [
    item.isDraft ? "DRAFT" : item.state,
    item.milestone && `milestone ${item.milestone}`,
    item.labels.length > 0 && `labels ${item.labels.join(", ")}`,
    item.headRefName && `branch ${item.headRefName}`,
    `by ${item.author}`,
  ].filter(Boolean);
  const lines = [`=== ${item.type} #${item.number}: ${item.title}`, `${facts.join(" | ")}\n${item.url}`, "", item.body.trim()];
  const older = item.commentCount - item.comments.length;
  if (older > 0) lines.push("", `(${older} older comments not shown)`);
  for (const comment of item.comments) {
    lines.push("", `--- ${comment.author}, ${comment.createdAt}`, comment.body.trim());
  }
  return lines.join("\n");
}

function runGh(query) {
  const args = ["api", "graphql", "-F", "owner={owner}", "-F", "name={repo}", "-f", `query=${query}`];
  try {
    return execFileSync("gh", args, { encoding: "utf8", maxBuffer: 64 * 1024 * 1024, stdio: ["ignore", "pipe", "pipe"] });
  } catch (error) {
    // gh exits 1 when any number is missing, and still prints the rest of the response.
    if (error.stdout?.trim().startsWith("{")) return error.stdout;
    throw new Error(error.stderr?.trim() || error.message);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const args = process.argv.slice(2);
  const json = args.includes("--json");
  const numbers = [...new Set(args.filter((arg) => arg !== "--json").map((arg) => arg.replace(/^#/, "")))];
  if (numbers.length === 0 || numbers.some((number) => !/^[1-9]\d*$/.test(number))) {
    console.error("Usage: scripts/gh-read.mjs [--json] <issue or PR number>...");
    process.exit(2);
  }
  try {
    const { items, missing } = readResponse(JSON.parse(runGh(buildQuery(numbers))), numbers);
    console.log(json ? JSON.stringify(items, null, 2) : items.map(format).join("\n\n"));
    if (missing.length > 0) {
      console.error(`No issue or pull request: ${missing.map((number) => `#${number}`).join(", ")}`);
      process.exitCode = 1;
    }
  } catch (error) {
    console.error(`Couldn't read from GitHub: ${error.message}`);
    process.exitCode = 1;
  }
}
