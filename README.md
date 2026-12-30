# Baros

Native SwiftUI workout tracker for iPhone with a SwiftData-backed offline workout log.

## Requirements

- Xcode 26+
- iOS Simulator runtime

## Commands

- Open `Baros.xcodeproj`. It is the committed source of truth: folders sync into their targets, so new files need no project edit, and build settings live in `Config/*.xcconfig`.
- Check what the branch changed before pushing: `scripts/check-changed.sh` (runs the matching CI checks, builds the app and test targets, and checks test hygiene)
- Queue a build behind other worktrees' builds: `scripts/build-slot.py <command>` (`--status` shows who is building)
- Run logic tests (macOS, no simulator): `swift test --package-path BarosCore`
- Build simulator app: `xcodebuild build -project Baros.xcodeproj -scheme Baros -destination generic/platform=iOS\ Simulator -derivedDataPath /private/tmp/codex-ios-app-derived-data`
- Run hosted unit and UI tests (pair with the logic tests above for full coverage): `xcodebuild test -project Baros.xcodeproj -scheme Baros -destination platform=iOS\ Simulator,name=iPhone\ 17,OS=26.0 -derivedDataPath /private/tmp/codex-ios-app-derived-data`
- Run hosted unit tests only: `xcodebuild test -project Baros.xcodeproj -scheme BarosUnitTests -destination platform=iOS\ Simulator,name=iPhone\ 17,OS=26.0 -derivedDataPath /private/tmp/codex-ios-app-derived-data`
- Run UI tests only: `xcodebuild test -project Baros.xcodeproj -scheme Baros -destination platform=iOS\ Simulator,name=iPhone\ 17,OS=26.0 -only-testing:BarosUITests -derivedDataPath /private/tmp/codex-ios-app-derived-data`

## Testing

Non-UI logic (models, persistence, sync, formatting, export, ownership, and the
workout engine) lives in the local Swift package `BarosCore/`, which builds for
iOS 26 and macOS 26. Its tests in `BarosCore/Tests/BarosCoreTests` run on macOS
with `swift test --package-path BarosCore` in seconds and need no simulator, so
use that loop for logic changes.

`BarosTests` stays hosted in `Baros.app` for the tests that need the app or UI
frameworks: SwiftUI and UIKit types, app lifecycle, the real app bundle and its
Info.plist, entitlements, Sentry adapters, Live Activities, and launch order.
Use the simulator for those, for `BarosUITests`, and for final evidence.

`BarosCore` must not import SwiftUI, UIKit, ActivityKit, StoreKit, Clerk,
Sentry, or ConvexMobile. When package code needs one of them, the package
declares a protocol or closure and the app supplies the adapter.

## CI

Pull requests classify changed paths before selecting the app checks; the
other checks run on every pull request. Pushes to `main` use path boundaries for
every workflow. A push also skips the app checks when its merged pull request
passed them on exactly the same files, which is the case whenever the branch was
up to date. If another change landed first, or the lookup fails, the push runs
them. The checks are:

- `baros-core-tests`: runs `swift test --package-path BarosCore` on macOS, with no simulator. It does not retry failed tests: without a simulator, a failure is almost always real.
- `ios-tests`: builds the app and both test targets once, then runs the hosted `BarosTests` and the four UI smoke tests on the same simulator. `ci_scripts/slim_simulator.sh` first turns off simulator services Baros doesn't use. If a new test needs one, add it to `keep` in `ci_scripts/simulator-services.json`. Two required checks report its parts:
  - `ios-unit-tests`: the hosted `BarosTests`.
  - `ios-ui-smoke`: four deterministic UI tests covering completed workout logging, workout/tab navigation, a settings-triggered sync request, and signed-out local-data reset.
- `convex-checks`: runs Convex Vitest coverage and Convex typecheck.
- `support-site-checks`: builds, checks, and tests the Astro support site, including any tracked release-asset contracts.
- `test-hygiene`: runs on every PR and fails when an added line in a Swift test target sleeps without an `allow-sleep:` reason, or skips a test without naming an issue or an `allow-skip:` reason. Rules live in `scripts/pr-checks.mjs`.

The Mac tests run only when something they build, read or run changes: the app, its
tests, its project or build settings, `app-ci.yml`, or a `ci_scripts/` file that
`app-ci.yml` uses. They also read `convex/auth.config.ts` and
`convex/syncSim/merge-vectors.json`, to check that the app and server agree. On any
other pull request the app jobs report as skipped, which satisfies the required checks
without using a Mac.
`convex-checks` and `support-site-checks` take about a minute, so they run on
every pull request, which lets `main` require them; their pushes to `main` keep
the path filters.

Dependabot opens one grouped PR per ecosystem for minor and patch updates, and
waits 7 days after a release before proposing it: weekly on Monday morning for
root npm and Swift packages, monthly for the support site and GitHub Actions.
Major updates arrive as separate PRs. `.github/workflows/dependabot-auto-merge.yml`
turns on auto-merge for the root npm dev-tools group (except root TypeScript) and the
support-site group when Dependabot opens the PR, but only while the repository
variable `DEPENDABOT_AUTO_MERGE` is `true`. Set it only while `main` requires
`convex-checks` and `support-site-checks`. Clearing it stops new PRs from being
armed; turn auto-merge off by hand on any PR already armed. GitHub Actions,
root TypeScript, Swift packages, root npm runtime dependencies such as `convex`, and
every major update wait for review.

`baros-core-tests` runs on GitHub's Intel Macs (`macos-26-intel`), which are less often all in use. `ios-tests` and the nightly UI suite need Apple silicon (`macos-26`), because ConvexMobile has no Intel simulator library. `phone-build` runs on `xcode-27`, the only image with the iOS 27 SDK, so phone builds can use what's new in iOS 27. The tests still build with Xcode 26.5, so put code that needs the newer SDK behind `#if compiler(>=6.4)`.

GitHub sometimes has no Mac free and gives up on a job after about 15 minutes, which fails the run without testing or uploading anything. `.github/workflows/retry-no-runner.yml` re-runs those jobs, for App CI, the nightly UI suite and phone build uploads, up to six attempts in all. It never re-runs a test or an upload that failed.

The iOS job uses two caches. `main` pushes save the Swift packages and Xcode's compile cache, and pull requests restore them, so a pull request recompiles only what it changed. `main` never restores compiled code, so it still builds everything from scratch. If a pull request build looks wrong in a way a clean build doesn't, delete the `xcode-compile-v1-` caches under Actions → Caches and rerun it.

The smoke step intentionally selects only the four tests below instead of making the full `BarosUITests` target part of the required PR gate. Each selected test uses the UI suite's deterministic reset and in-memory launch helper. If an app job fails, first inspect the GitHub Actions log. A failed iOS job also uploads its `.xcresult` bundle and test log for local Xcode inspection; a failed `baros-core-tests` job uploads its `swift test` log.

Run the exact UI smoke shard locally with:

```sh
rm -rf /private/tmp/BarosUISmoke.xcresult
xcodebuild test \
  -project Baros.xcodeproj \
  -scheme Baros \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' \
  -only-testing:BarosUITests/BarosUITests/testLogWorkoutSmoke \
  -only-testing:BarosUITests/BarosUITests/testTabNavigationAndFinishSheetSmoke \
  -only-testing:BarosUITests/BarosUITests/testSettingsEditRequestsSyncInUITestMode \
  -only-testing:BarosUITests/BarosUITests/testDeleteLocalDataReturnsToSettingsAfterReset \
  -derivedDataPath /private/tmp/baros-ui-smoke-derived-data \
  -resultBundlePath /private/tmp/BarosUISmoke.xcresult
```

The command must execute exactly 4 tests with no failures. CI reads the result bundle and fails the smoke gate unless `totalTestCount` is exactly 4, so a stale selector cannot silently reduce coverage.

The canonical local UI-suite command is the `Run UI tests only` command above. Keep the full UI target out of the required PR gate until issue #63 establishes repeated full-suite stability.

Before adding a UI test, read the UI-test policy in `AGENTS.md` → "UI tests"; most changes need only a unit test.

### Nightly full UI suite

`.github/workflows/ios-ui-nightly.yml` runs the whole `BarosUITests` target (`-only-testing:BarosUITests`) every night at 12:23 AM Central (`timezone: "America/Chicago"`, so it follows daylight saving) on `main`, unless the suite has already run on `main`'s current commit (see below). It has no `pull_request` or `push` trigger, so it is never a PR check. Its `ios-ui-full` job uses the smoke job's Xcode 26.5 / iOS 26.5 simulator setup, with the same services off, and runs on one simulator with parallel testing disabled. It retries a test that fails an assertion once, like the smoke gate.

- **Per-test limit:** each test attempt gets at most 30 minutes. A test that exceeds it fails without a retry, and the suite continues, so one stuck test can't use up the run. The limit guards against hangs, not slowness: the slowest healthy test, `testLinkModeKeepsScrolledCardsInPlaceInBothLists`, takes about 8 minutes locally and is projected to take 19–28 minutes on the hosted runner.
- **Step and job limits:** the test step has 240 minutes and the job 255. A full run takes about an hour and a half on a hosted runner, including the build. Sharding by test class is the next step if it outgrows that.

The run log and step summary list:

- the executed, passed, failed, and skipped test counts from the `.xcresult`
- tests that passed only on retry, from `ci_scripts/report_retried_tests.py`
- tests that still failed, from `ci_scripts/report_failed_tests.py`. If the run was cut off before the `.xcresult` was finished, the script reads the names from the log instead. From the log it also reports tests that exceeded their time limit, crashed the test runner, or were still running when the log ended.

A failed run uploads its `.xcresult` and log as the `BarosUIFull-xcresult` artifact.

GitHub starts scheduled runs on a best-effort basis and can delay them by hours when it is busy, so a "nightly" failure email may arrive in the afternoon.

Before any macOS job, a cheap `nightly-change-detection` job on `ubuntu-latest` checks whether an `ios-ui-full` job has already run the suite on `main`'s HEAD commit, meaning its check run ended `success`, `failure`, or `timed_out`. If one has, the scheduled run skips `ios-ui-full` and never reserves a macOS runner, and the tracking issue is left as it is. A job that no macOS runner picked up ends `cancelled` (its run still reports `failure`), and a gated-off job ends `skipped` (its run reports `success`). Neither counts, so the next night retries the same commit. The check runs belong to the commit, not a branch, so a manual run of the suite on that exact commit, from any branch, also counts. A manual `workflow_dispatch` always runs the suite. A re-run of a scheduled run also always runs it. If the check runs can't be read, the gate runs the suite rather than skipping it.

The gate also skips a scheduled run when the suite passed on the last commit it ran on and nothing it builds or runs has changed since, so a night of only docs, site or Convex commits costs no macOS time. If that last run failed, the suite runs again.

Runs on `main` keep one tracking issue, **Nightly full UI suite is failing**, in sync. A failed run opens the issue, or comments on it if it is already open, with the run link and the failed test names. The next passing run closes it. Runs on other branches leave the issue alone.

Trigger a run manually from the Actions tab (**iOS UI Nightly** → **Run workflow**), or with:

```sh
gh workflow run ios-ui-nightly.yml --ref main
```

Use `--ref <branch>` to test a branch. GitHub only dispatches workflows whose file already exists on `main`.

Repeated green nightly runs are the evidence issue #63 needs before a 15–20 test tier is promoted into the PR gate. If the suite outgrows the timeout, shard it across 2–3 jobs by test class. Most tests are currently in the `BarosUITests` class, so that class would have to be split first for the shards to be balanced.

Local equivalents:

```sh
swift test --package-path BarosCore
xcodebuild test -project Baros.xcodeproj -scheme BarosUnitTests -destination platform=iOS\ Simulator,name=iPhone\ 17,OS=26.5 -derivedDataPath /private/tmp/codex-ios-app-derived-data
pnpm install --frozen-lockfile
pnpm run convex:test
pnpm run convex:typecheck
```

### Phone builds for pull requests

Every pull request that changes the app itself, not only its tests or CI, gets a TestFlight build you can install from anywhere. When its App CI checks pass, the pull request gets a comment with the build number and a link that opens **Baros Dev** in TestFlight. Baros Dev is a separate app in App Store Connect (`com.kevintatooles.LiftingLog.dev`), so these builds never mix with production Baros, and Apple marks them internal-only.

- Build numbers end with the pull request's number: `29713546.669` is #669. The first part is the upload time, so newer uploads always sort first. To try another pull request, install its build from the earlier builds in TestFlight. Only one Baros Dev is installed at a time. Turn off automatic updates for Baros Dev in TestFlight, or it replaces the build you chose.
- A phone build is the Debug app Xcode installs: dev Convex and Clerk, and developer diagnostics. It uses the shared dev Convex deployment, so push a pull request's backend changes there before testing them.
- `phone-build` in `app-ci.yml` archives the app without any secrets. `phone-build.yml` then signs and uploads it from `main`'s code, so pull request code never runs beside the signing certificate. Dependabot and fork pull requests get no build.
- Apple stops an app's uploads for a day after about 20. When that happens, `upload-phone-build` fails; re-run it the next day. It isn't a required check.
- The `testflight` GitHub environment, which only `main` can use, holds `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY` (the .p8 file's text), `DISTRIBUTION_CERTIFICATE` (a base64 .p12) and `DISTRIBUTION_CERTIFICATE_PASSWORD`. The certificate lasts a year. A new entitlement or app extension must also be set up under Identifiers in the Apple developer account.

## Convex Setup

Convex auth requires the Clerk JWT issuer domain to be configured on each Convex deployment. For the current development Clerk instance, set:

```sh
pnpm exec convex env set CLERK_JWT_ISSUER_DOMAIN 'https://glad-krill-22.clerk.accounts.dev'
```

Then push the backend functions to the development deployment:

```sh
pnpm exec convex dev --once
```

Do not rely on a backend fallback for this value. Staging and production deployments should set their own Clerk issuer domain before deploying Convex functions.

### Copy your account to dev

`scripts/copy-account-to-dev.mjs` makes your dev account match your production account, so dev has real history to test on. It replaces the dev account's workouts, exercises, templates and settings, and touches no other account. Production is only read.

1. Sign in to Convex once per Mac with `pnpm exec convex login`.
2. Put the two Clerk user ids in `~/.config/baros/copy-account.json`:

   ```json
   { "productionUserId": "user_…", "devUserId": "user_…" }
   ```

3. Preview, then copy:

   ```sh
   node scripts/copy-account-to-dev.mjs
   node scripts/copy-account-to-dev.mjs --apply
   ```

Run it again whenever dev gets stale. It uploads only what differs, and undoes anything you changed or deleted in dev. Each copy first saves the dev account to `~/.config/baros/dev-backups/`. Those files hold your workouts, so never attach one to an issue or PR.

### Connected Assistants (MCP)

`convex/http.ts` serves the MCP server that Connected Assistants use (ADR `0005-connect-assistants-through-one-baros-owned-mcp-endpoint.md`). It answers 503 until the deployment has these variables as well as `CLERK_JWT_ISSUER_DOMAIN`:

- `CLERK_SECRET_KEY`: the secret key of the same Clerk instance, used to check each access token.
- `MCP_RESOURCE_URL`: the address people connect to, such as `https://<deployment>.convex.site/mcp` on a development deployment. Clerk issues tokens for this exact address, so changing it disconnects everyone.

Clerk needs three settings under **OAuth applications → Settings**: **Publish CIMD support** on, **Access token format** set to opaque, and **Include Audience** on. The server refuses JWT access tokens, because they keep working after someone disconnects.

### Production Convex reference

Release builds point at the production Convex deployment:

```sh
https://sensible-reindeer-16.convex.cloud
```

Use this section when preparing an App Store release candidate or troubleshooting production auth/sync. Routine app changes do not require running the full production smoke every time.

The production Clerk JWT template is configured for Convex:

- JWT issuer: `https://clerk.baros.fit`
- JWT audience: `convex`

Verify the production Convex deployment uses the matching issuer domain:

```sh
pnpm exec convex env --prod get CLERK_JWT_ISSUER_DOMAIN
```

#### Production deploys

Every push to `main` that touches the backend deploys to production. The `deploy` job in `.github/workflows/convex-ci.yml` runs only after `convex-checks` passes. It never runs on pull requests. It reads `CONVEX_DEPLOY_KEY` from the `convex-production` GitHub environment. That environment is separate from Vercel's `Production` environment, which belongs to the support site. Check the Actions tab to see what shipped and when.

Merging to `main` is deploying, so every backend change must keep working with every app build still installed. Users update the App Store build late, or never. Remove a public function, or tighten its arguments or return shape, only after no supported build calls it. Schema changes must accept the data already in production. Convex rejects a deploy whose schema doesn't match existing documents, and the run fails without shipping.

Deploy by hand only as a fallback, for example when the Action is broken or production needs a redeploy without a new commit. Deploy from an up-to-date `main` so production still matches it:

```sh
pnpm exec convex deploy
pnpm exec convex function-spec --prod
```

#### Production backups

`.github/workflows/convex-backup.yml` exports all production data at 2:41 AM Central every night, checks the ZIP, and stores it in the private R2 bucket `baros-convex-backups` as `nightly/<UTC time>.zip`. R2 deletes each one after 30 days. Until then a bucket lock stops the workflow's key from changing or deleting it.

A run that makes no backup opens the issue **Nightly Convex backup is failing**, assigned to the repo's owner, and the next good run closes it. `.github/workflows/convex-backup-check.yml` opens the same issue at 8:11 PM Central if there was no good backup in the last day, in case GitHub never started one. Both stop if GitHub turns schedules off, which it does after 60 days without repo activity. To back up before a risky merge, run it by hand:

```sh
gh workflow run convex-backup.yml --ref main
```

The `convex-backup` GitHub environment holds its settings and accepts only `main`:

| Name | Kind | Value |
| --- | --- | --- |
| `CONVEX_BACKUP_KEY` | Secret | Production deploy key with only `deployment:backups:create`, `deployment:backups:view`, and `deployment:backups:download` |
| `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY` | Secret | R2 API token with Object Read & Write on this bucket only |
| `R2_ENDPOINT_URL` | Secret, to keep the account ID out of the public logs | `https://<account id>.r2.cloudflarestorage.com` |

**The repo is public, so never attach a backup, or rows from one, to an issue, PR, or workflow artifact.**

##### Recover some records

Use this for a lost note, set, or workout. A deleted workout needs no backup, so go straight to step 4. The other steps leave production alone until you know what to fix.

1. Download the backup from R2 in the Cloudflare dashboard to a new folder outside the repo.
2. Copy `package.json`, `pnpm-lock.yaml`, and `convex/` into that folder and run `pnpm install`. In a new terminal there, start a local Convex server. It runs only on your Mac and needs no login. The `unset` matters: a Convex setting left in the terminal, such as a deploy key, would send these commands and the backup to that deployment instead.

   ```sh
   unset CONVEX_DEPLOY_KEY $(env | grep -o '^CONVEX[^=]*')
   export CONVEX_AGENT_MODE=anonymous
   pnpm exec convex dev
   ```

   The first push stops until you run `pnpm exec convex env set CLERK_JWT_ISSUER_DOMAIN https://example.clerk.accounts.dev` in a second terminal, after the same `unset` and `export`.
3. In that second terminal, load the backup and look up the old values:

   ```sh
   pnpm exec convex import --replace-all <backup>.zip
   pnpm exec convex run --inline-query 'await ctx.db.query("loggedExercises").take(5)'
   ```

4. Put the values back in production. Phones apply their own rules to what comes back, so the way depends on what was lost:
   - **A deleted workout:** production keeps its content. This makes a copy under new ids:

     ```sh
     pnpm exec convex run --deployment sensible-reindeer-16 syncRepair:restoreWorkoutAsCopy '{"sessionRowId":"<_id>"}'
     ```

     It is a dry run until you add `"dryRun":false`. Read its counts first: it also brings back sets removed up to a day before the workout was deleted, unless you pass `childrenDeletedSince`.
   - **A record that still exists, with wrong values:** write a reviewed internal mutation that sets the old values. Give each row a `serverUpdatedAt` from `serverVersionAllocator`, or phones never download it. Set `updatedAt`, `syncOrder`, and a logged exercise's `layoutSyncOrder` to the current time in seconds, or to `versionStepSeconds` above the highest of the row's current values if that is later. Otherwise a late upload can overwrite it. Check the values again after the person's phones sync: an older build with a fast clock can still win.
   - **Any other deleted record:** insert it, and only the children lost with it, with new `clientId`s, links that point to them, and new times as above. A phone that has the deletion deletes the old ids again.
5. Delete the folder. It holds users' workouts.

##### Restore everything

For damage across many accounts, such as a bad migration. `scripts/restore-convex-backup.mjs` starts from the current data and undoes only the damage, so workouts logged since the backup stay. Work in the repo, on the commit production runs, and keep every file in a new folder outside it.

1. Pause production in the Convex dashboard (Settings → Pause Deployment). Phones can't sync, and functions and hourly jobs don't run, until you resume it. If a deploy caused the damage, merge its fix now; deploys work while production is paused.
2. Download the last good backup from R2, and save the current data even if it is broken. Don't use the workflow for this: it refuses an export with an empty workout table.

   ```sh
   pnpm exec convex export --deployment sensible-reindeer-16 --include-file-storage --path <folder>/current.zip
   ```

3. Repair it on your Mac. The command needs Node 24 or later and contacts nothing:

   ```sh
   node scripts/restore-convex-backup.mjs --backup <folder>/<backup>.zip --current <folder>/current.zip --out <folder>/restored.zip
   ```

   It counts three kinds of difference. Rows that **vanished** always come back. Add `--undo-changes` only if the damage **changed** values, and `--undo-deletions` only if it **deleted** records: each applies to every account, so it also undoes what people did themselves since the backup. Records come back as they last were, including workouts and sets added since the backup.
4. If it lists accounts with nothing left, look for each one in Clerk. Put the ids of any that are gone in a file, and run step 3 again with `--skip-owners <file>` and a new `--out`.
5. Check `restored.zip` in a local Convex server, with steps 2 and 3 of "Recover some records".
6. Import it, read the plan it prints before you confirm, and resume production:

   ```sh
   pnpm exec convex import --deployment sensible-reindeer-16 --replace-all <folder>/restored.zip
   ```

7. Open the app and check that it syncs. To go back, pause again and import `current.zip`.
8. Delete the folder. It holds users' workouts.

A row that vanished goes back as it was in the backup. A phone with a newer copy keeps it, and the next edit there updates the server.

#### Production smoke

For RC validation or production auth/sync troubleshooting, run a focused production smoke:

1. Sign in with the production Clerk account flow from a Release or TestFlight build.
2. Confirm Settings shows Sync Status: Up to date.
3. Exercise the release smoke flow that needs Convex auth, such as account deletion.
4. If a direct `authSmoke:me` check is needed, run it from a Debug build temporarily pointed at the production Clerk and Convex values because Developer Diagnostics is Debug-only.

Record smoke-test evidence on the relevant release issue when the check is part of release validation.
