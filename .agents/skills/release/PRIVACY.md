# Privacy

The **disclosures** are the three places that say what Baros collects: the privacy policy at baros.fit/privacy (`SupportSite/src/pages/privacy.astro`), the "App Privacy Worksheet" in `docs/release/app-store-submission-pack.md`, and the App Privacy answers in App Store Connect. Every release leaves all three true for the candidate. App Review reads the live policy, so the policy changes before submission, unlike the listing's site PR, which waits for release.

Kevin delegates the wording: write it, merge it, and report it in the step 7 summary.

## 1. Compare

Start once the base is fixed, alongside What's New. In the base range's `release-diff.mjs` output, take every file under the **Privacy policy** signal, plus every PR that adds a third-party service, a permission prompt, a new kind of stored or synced data, or new diagnostic fields. For each one, read the diff and check the policy and the worksheet against it:

- what data is collected, and from whom (signed-in, signed-out, or both);
- which provider receives it, and why;
- whether it is linked to the account, used for tracking, or used for analytics;
- how a user exports or deletes it.

Then read the policy start to finish for any statement the range made false: a removed provider, a renamed Settings path, a claim tied to an old version.

**Done when** every signal hit and every such PR is either already described accurately or on a list of edits. With no edits, confirm `curl -s https://baros.fit/privacy` serves the policy text on `main`, and the step 7 summary carries one line: `Privacy: no disclosure changes — <why>`.

## 2. Privacy PR

On a branch from `main`, edit `privacy.astro` and the worksheet together, and set `lastUpdated` to today. Keep the policy's voice: short, plain statements naming the data, the provider, and the reason. Describe only what the base range ships.

Run `pnpm -C SupportSite test`. Open the PR with the `file-pr` skill, with before/after screenshots of each changed policy section per `AGENTS.md`, and merge it once checks are green. baros.fit deploys from `main`.

**Done when** the PR is merged and `curl -s https://baros.fit/privacy` serves the edited text.

## 3. App Privacy answers

The App Store Connect API cannot reach the App Privacy answers. Read the "App Privacy Worksheet" section in `git diff v<previous> origin/main -- docs/release/app-store-submission-pack.md`. When it changed since the last release, whether in step 2 or in a PR in the range, ask Kevin to make App Privacy in App Store Connect describe what the candidate ships — its data types, account linkage, purposes, and tracking — or walk the page with him in the in-app browser, before step 7.

**Done when** Kevin confirms App Privacy describes the candidate, or the worksheet section is unchanged since `v<previous>`.
