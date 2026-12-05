<!--
Title: `type(scope): subject`, naming a real symbol when one carries the change.
Body: a one-minute briefing under 40 lines (excluding screenshot tables and media).
Keep these `##` headings in order, delete each comment once filled, and drop empty sections.
-->

## Why

<!-- Problem or motivation in a sentence or two. Add `Closes #<n>` or `Refs #<n>` when linked to an issue. -->

## What changed

<!-- Concise summary of the changes (bullets work well). -->

## Scope

<!-- Boundaries of this PR and anything intentionally left out or deferred. -->

## Tradeoffs

<!-- Only rejected alternatives a reviewer would otherwise ask about. Drop if empty. -->

## Blast Radius

<!-- Side effects, downstream callers, data-safety impact, or Convex production compatibility (README → "Production deploys"). Drop if empty. -->

## Verification

<!--
Commands run (starting with `scripts/check-changed.sh`) and their results.
- Bug fixes: how it reproduces on main, and the test that fails without the fix.
- High-risk areas (stored data/sync, account/reset/recovery, Convex): include the proof listed in AGENTS.md → "High-risk changes".
- Visual / interaction evidence (build and test success do not substitute for visual evidence):
  - UI or visual changes: before/after screenshots (or screenshots of the new screen/state for new UI).
  - Motion, timing, gestures, navigation, or other interactions: a short screen recording showing the changed behavior.
  - Capture from the running app after the final relevant changes, and state the device/simulator, iOS version, and commit.
  - Attach it to the PR and check that it renders, following `.github/pull_request_evidence.md`. Never commit PR-only screenshots or recordings (including `.github/pr-assets/`).
  - Presentation files changed with no visible UI or interaction change: explain why here.
-->
