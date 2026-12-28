# AGENTS.md

## Pull requests

- Before opening a PR, read `.github/pull_request_template.md` and follow its format (`gh pr create --body-file` and PR tools skip the template automatically).
- Never open a draft pull request unless the user explicitly asks for one; otherwise, open a regular, ready-for-review pull request.
- Check any behavior change in the running app before calling it done, with the `verify-baros` skill (`.agents/skills/verify-baros/`). Its `features/` map has a recipe per user flow. If you change a flow it covers, update that recipe in the same PR.
- `.github/pull_request_evidence.md` says which screenshots and recordings a PR needs, and how to capture and attach them.
- The merged PR is the record. Plans, QA notes, and evidence go in the PR or its issue; only durable decisions go in the repo, in `docs/adr/`.

## High-risk changes

Changes in these areas carry extra implementation and verification requirements:

- **Stored data models:** keep new fields optional or defaulted, and add a `BarosCore` test that opens a store written with the shipped models and checks every row survives the migration, as `SyncSchemaMigrationTests` does.
- **Sync or edits to saved data:** add a test that fails without the change for each behavior it changes, and verify the existing sync tests pass.
- **Sign-out, local-data reset, account deletion, or workout recovery:** run that flow's `BarosUITests` on a pool simulator with `-only-testing:BarosUITests/<Class>/<test>`. Don't run the whole suite for this; the nightly run covers it on `main`.
- **Convex:** merging `convex/` changes to `main` deploys them to production. Before changing a public Convex function or the schema, read README → "Production deploys" to keep installed app builds working.

## Xcode project

- `Baros.xcodeproj` is the source of truth; nothing generates it. Each target's folder is synchronized, so adding, moving, or deleting a file needs no project edit. The exception is a file another target also builds, such as those in `Baros/Shared/LiveActivity` and `Baros/Shared/WatchLink`: the `Baros` folder's exception set for that target lists each one, so add a new shared file there (in Xcode, tick the target under Target Membership). Any other file in a synced folder, such as a README, is copied into the bundle unless the exception set excludes it, as it does `Info.plist` and the entitlements.
- In an `xcodebuild` command you write yourself, add `$(scripts/compile-cache.py)`, unquoted, to reuse files other worktrees already compiled. If a build result looks wrong, build once with `BAROS_COMPILE_CACHE=off` to rule the cache out.
- Build settings live in `Config/*.xcconfig`: `Base` for the project, one file per target, and `.Debug`/`.Release` files for per-configuration values. Keep the pbxproj's `buildSettings` empty.
- Run Script phases call scripts in `scripts/xcode/`; edit the script, not the phase.
- In an `xcodebuild` command you write yourself, pass `-clonedSourcePackagesDirPath "$(scripts/shared-packages.py)"` with `-disableAutomaticPackageResolution`. It reuses one package folder for every worktree with the same `Package.resolved`; without it, each new DerivedData unpacks its own 4 GB copy. Leave both out when you change package versions.
- Structural changes (targets, packages, build phases) are rare. Prefer making them in Xcode. Keep any hand edit to the pbxproj minimal, and verify it by building every shared scheme.

## Testing

- To build the app, run `.agents/skills/verify-baros/scripts/build.sh <derived-data-dir>`. It prints only the path of the built app, or the end of the log if the build fails.
- Before you push, run `scripts/check-changed.sh`. It runs the CI checks for the paths the branch changed, builds the app and test targets, and checks test hygiene. Hosted `BarosTests` and `BarosUITests` need a simulator, so run the affected ones yourself; CI's `ios-unit-tests` runs all of `BarosTests`.
- Start every local compile you run yourself with `scripts/build-slot.py`, as in `scripts/build-slot.py xcodebuild build-for-testing …` or `scripts/build-slot.py swift build …`. Each build uses all the cores, so the script lets only as many run at once as this Mac can handle and queues the rest. `check-changed.sh` and `verify-baros` already use it. A build that says it is waiting is fine: don't kill it, or start a second one.
- Once built, a hosted `BarosTests` class takes about 5 seconds, or 30 on a simulator that just booted. If no test has started after a minute, don't wait for `xcodebuild` to give up, which takes over 5 minutes. Run `sample <pid> 1` on the `Baros.app/Baros` process. If it is stuck in `open`, macOS is holding back files on an external drive until someone answers its permission prompt. Tell the user, and don't answer the prompt yourself. Until it is answered, build from a copy of the checkout on the internal disk, because some tests also read source files through `#filePath`. Pass `-collect-test-diagnostics never` when you retry.
- Tests wait on events, not time. A new sleep in a test target needs `// allow-sleep: <why>` at the end of its line or as a comment on the line directly above. A new skip names its tracking issue (`#403`) or carries `// allow-skip: <why>` in the same places. CI's `test-hygiene` check enforces both on added lines; it catches the common calls, and the rule covers every way of waiting on time.
- Logic lives in the `BarosCore` package. Test it on macOS with `swift test --package-path BarosCore`; that is the default loop for any change outside SwiftUI views and app wiring.
- New logic and its tests go in `BarosCore` when they need only Foundation, SwiftData, or other cross-platform frameworks. Code that imports SwiftUI, UIKit, ActivityKit, StoreKit, Clerk, Sentry, or ConvexMobile stays in `Baros/`; when package code needs it, define a protocol in the package and keep the adapter in the app, as `CurrentOwnerAdapters` and `ConvexClientFactory` do. Mark only what the app uses `public`.
- Name test `UserDefaults` suites `"<TestType>.\(UUID().uuidString)"`. Every `swift test` process on the Mac shares one preferences store, so a fixed suite name collides with other worktrees' runs.
- Reserve a simulator only for hosted `BarosTests` (UI types, app lifecycle, the real bundle and entitlements, launch order), `BarosUITests`, and final PR evidence.

## UI tests

A full `BarosUITests` run takes about two hours in CI, so the suite covers only behavior that lives in the UI layer.

- Cover a bug fix or feature with a unit test by default: in `BarosCore/Tests` for package logic, or `BarosTests/` for app-layer code (see Testing). That includes values, formatting, sorting, sync and auth decisions, and save-failure handling.
- Add or extend a UI test only for:
  - layout or Dynamic Type;
  - keyboard and focus;
  - gestures and hit targets;
  - navigation, sheets, and presentation;
  - persistence across relaunch or backgrounding;
  - the end-to-end data-safety flows: sign-out, local-data reset, account deletion, and active-workout recovery.
- Add assertions to an existing flow test that already passes through the screen before writing a new test.
- Build on the shared helpers in `BarosUITests/BarosUITests.swift`: launch with `makeApp`, seed state with `--uitest-*` launch arguments (`UITestFixtureSeeder`), and wait with `waitToExist`, `waitToDisappear`, or `waitUntil`, not sleeps. XCTest's own waiters add about 1 s per call; the `waitUntil` doc comment explains why, and names the one case where `waitForExistence` still fits.
- The four `ios-ui-smoke` tests and CI's `totalTestCount == 4` check change only on purpose, with the README "CI" section and `.github/workflows/app-ci.yml` updated in the same PR.

## Review guidelines

- Treat as P0 any change that can lose or overwrite a user's logged workouts: sync merges, SwiftData model changes, sign-out, local-data reset, account deletion, and active-workout recovery.
- Flag a PR whose `## Blast Radius` misses data-safety or downstream impact, or that touches a high-risk area without the proof listed in "High-risk changes".
- Flag a change to a public Convex function's arguments or return shape, or to `convex/schema.ts`, that installed builds can't handle (README → "Production deploys").
- Flag logic tested through `BarosUITests` or hosted `BarosTests` that `BarosCore` could test, and new UI tests outside the list in "UI tests".
- Flag new tests that repeat a case an existing test covers, or check what the types already guarantee.
- Flag each new `allow-sleep:` or `allow-skip:` whose reason doesn't hold up.
- Flag a visible UI change without the evidence `.github/pull_request_evidence.md` asks for, and a no-visual-impact claim in `## Verification` that the diff contradicts.

## Simulators

- Follow the `simulators` skill, which is installed per user. In short: use only the devices in `~/.agents/simulators/simulator-pool.json`, by UUID, one per session. Never create, clone or erase a simulator, and never install a runtime.
- A hook reserves a device when you first use it, and blocks one that another session has. It is registered for Claude, Codex and Antigravity in `.claude/settings.json`, `.codex/hooks.json` and `.agents/hooks.json`. The script itself is installed per machine, and without it the hook does nothing.
- In T3 Code, use `device_list` and `device_open` to select the device and expose it in the Device panel. Use the returned `agent-device` command for app launches, interaction, screenshots, and recordings, and `device_screenshot` to inspect the screen. Follow the device tools' ownership and error guidance. Do not bypass them with `simctl`, `idb`, or `adb` for those actions; build, install, log, and test-runner commands remain available.

<!-- convex-ai-start -->

This project uses [Convex](https://convex.dev) as its backend.

When working on Convex code, **always read
`convex/_generated/ai/guidelines.md` first** for important guidelines on
how to correctly use Convex APIs and patterns. The file contains rules that
override what you may have learned about Convex from training data.

Convex agent skills for common tasks can be installed by running
`npx convex ai-files install`.

<!-- convex-ai-end -->

## Agent skills

`.agents/skills` holds only skills specific to this repo, and `.claude/skills` links to it. The workflow skills these docs name, such as `/triage`, `/wayfinder`, and `/domain-modeling`, come from `mattpocock/skills`, installed per user.

### Issue tracker

Issues live in GitHub Issues for `Tatooles/baros`; external PRs are not a triage surface. For issues, milestones, and linking PRs to issues, see `docs/agents/issue-tracker.md`.

### Triage labels

Use the default five-label triage vocabulary. See `docs/agents/triage-labels.md`.

### Domain docs

Use a single-context domain docs layout. See `docs/agents/domain.md`.
