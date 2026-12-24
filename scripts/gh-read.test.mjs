import assert from "node:assert/strict";
import { test } from "node:test";

import { buildQuery, format, readResponse } from "./gh-read.mjs";

const issue = {
  __typename: "Issue",
  number: 7,
  title: "Rest timer drifts",
  state: "OPEN",
  url: "https://github.com/o/r/issues/7",
  body: "It drifts.",
  author: { login: "kevin" },
  milestone: null,
  labels: { nodes: [{ name: "bug" }] },
  comments: { totalCount: 3, nodes: [{ author: null, createdAt: "2026-12-01T00:00:00Z", body: "Seen again." }] },
};

test("every number asked for goes into one query", () => {
  const query = buildQuery(["7", "9"]);
  assert.match(query, /n7: issueOrPullRequest\(number: 7\)/);
  assert.match(query, /n9: issueOrPullRequest\(number: 9\)/);
});

test("items keep the order asked for, and a number that doesn't exist is reported", () => {
  const response = {
    data: { repository: { n7: issue, n9: null, n8: { ...issue, __typename: "PullRequest", number: 8 } } },
    errors: [{ type: "NOT_FOUND", message: "Could not resolve" }],
  };
  const { items, missing } = readResponse(response, ["8", "9", "7"]);
  assert.deepEqual(items.map((item) => [item.type, item.number]), [["pr", 8], ["issue", 7]]);
  assert.deepEqual(missing, ["9"]);
});

test("a failure other than a missing number is never passed off as a result", () => {
  const limited = { data: { repository: { n7: null } }, errors: [{ type: "RATE_LIMITED", message: "Slow down" }] };
  assert.throws(() => readResponse(limited, ["7"]), /Slow down/);
  assert.throws(() => readResponse({ errors: [{ message: "Bad credentials" }] }, ["7"]), /Bad credentials/);
});

test("printed items say when older comments were left out", () => {
  const { items } = readResponse({ data: { repository: { n7: issue } } }, ["7"]);
  const text = format(items[0]);
  assert.match(text, /=== issue #7: Rest timer drifts\nOPEN \| labels bug \| by kevin/);
  assert.match(text, /2 older comments not shown/);
  assert.match(text, /--- ghost, 2026-12-01T00:00:00Z\nSeen again\./);
});
