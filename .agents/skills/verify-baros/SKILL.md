---
name: verify-baros
description: Drive the real Baros iPhone app on a pool iOS Simulator to prove a change works the way a user meets it, and capture screenshot and accessibility-tree evidence. Use when verifying a UI or behavior change in the running app, capturing screenshots or recordings from it, or reproducing a bug by hand, rather than writing or running XCTest.
---

# Verify Baros

Baros is a SwiftUI iPhone workout tracker. The surface is the iOS app; there is no web UI, and the Convex backend and support site are out of scope here. You drive the Debug build on a shared pool simulator with the T3 device tools' `agent-device` CLI, seed state with the app's own `--uitest-*` launch arguments, and prove behavior through the accessibility tree plus screenshots.

Start with [features/README.md](features/README.md): it indexes the feature recipes and the baseline every recipe assumes.

## Rules that protect other sessions

- Use only devices in `~/.agents/simulators/simulator-pool.json`, by UUID. Never create, clone, or erase a simulator, and never install a runtime. Use an iOS 27 slot. Use the iOS 26 device only for the checks in [Light mode, text size, and iOS 26](#light-mode-text-size-and-ios-26), or for normal QA when both iOS 27 slots are busy. Skip the watchOS device.
- One device per session. Check that a device is free before you open it (Launch step 2). If another session holds it, follow [Busy devices](#busy-devices).
- Put build output at an absolute path in your scratchpad, or at `<worktree>/DerivedData/baros-verify`, which git ignores. Never put it anywhere else in the checkout.
- Always launch with `--uitest-in-memory-store`, and never add `--uitest-reset-persistent-store`. Leaving out the in-memory flag puts the app on the simulator's saved store. The reset flag deletes that store's files even when the in-memory flag is also set. The in-memory store starts empty on every launch, so two runs can't corrupt each other or saved data. Two agents can't share one simulator, though: the device lease is the isolation boundary.
- The baseline flags write the dev app's `UserDefaults` on that simulator, including first-run seen, RPE, and appearance. That's what `BarosUITests` does on these pool devices, so no restore is needed. Never point these flags at a person's own install.

## Launch

1. **Build** the Debug app. A cold build takes several minutes, and a warm rebuild about 20 seconds. The script's stdout is only the `.app` path, and it exits non-zero on failure. Replace the path with your own absolute scratchpad path:

   ```sh
   APP="$(.agents/skills/verify-baros/scripts/build.sh "/abs/path/to/scratchpad/baros-dd")" || exit 1
   ```

   On failure, stop and read the last lines it printed, or `<derived-data>/baros-verify-build.log`. Never continue with an empty `$APP`. Agent tools often start a new shell for each command, so `$APP` and `$AD` don't carry over. Paste the literal paths into later commands: `<derived-data>/Build/Products/Debug-iphonesimulator/Baros.app`, and the `agentDevice.command` path from `device_open`.

   Debug matters: the `--uitest-*` flags are compiled out of Release. Use the script, not the README's generic simulator build. That command builds x86_64 too and fails to link, because the ConvexMobile xcframework has no x86_64 simulator slice. The script builds only the host architecture.

2. **Open a pool device** in T3 Code. First check that it's free with `.agents/skills/verify-baros/scripts/doctor.sh <pool-udid>`. With no app path, the doctor checks only who holds the device, and prints `doctor: ready` when it's free. Then call `device_list`, and `device_open` with `hostId: "local"` and the pool UUID. It boots the simulator, shows it in the user's Device panel, and returns `agentDevice.command` and `agentDevice.session`. Call that path `AD` below; it is pinned to the device and session, so it takes no `--udid` or `--session`. Pass the session to later doctor runs as `AD_SESSION`, so the doctor recognizes your own claim. The simulator hook reserves the device on your first simulator call.

3. **Install** the build:

   ```sh
   "$AD" install com.kevintatooles.LiftingLog.dev "$APP"
   ```

4. **Launch** with the baseline arguments. Pass each argument as its own `--launch-args=<arg>`:

   ```sh
   "$AD" open com.kevintatooles.LiftingLog.dev --relaunch \
     --launch-args=--uitest-in-memory-store \
     --launch-args=--uitest-force-signed-out-auth \
     --launch-args=--uitest-skip-first-run-experience \
     --launch-args=--uitest-reset-app-appearance \
     --launch-args=--uitest-reset-exercise-picker-sort \
     --launch-args=--uitest-reset-home-ring-period \
     --launch-args=--uitest-reset-signed-out-reminder \
     --launch-args=--uitest-enable-rpe
   ```

   Add a recipe's seed arguments after these. An argument that takes a value is two `--launch-args` entries, such as `--launch-args=--uitest-seed-completed-bench-workout --launch-args="Push Day"`.

5. **Ready** means the Home screen is usable, not just that the process started:

   ```sh
   "$AD" wait id=HomeTitle 15000
   "$AD" wait id=StartWorkoutButton 5000
   ```

   On a fresh in-memory launch, Home shows `No workouts yet.` If onboarding, a What's New sheet, or a sign-in reminder shows instead, a reset or skip argument is missing. `open` prints only `Opened:`, so check readiness with these waits.

Each relaunch with `--relaunch` and `--uitest-in-memory-store` starts from an empty log plus the seeded fixtures. That replaces teardown between recipes.

## Doctor

Run this after Launch step 3 (install) and before driving, and again whenever anything looks off. It needs a booted device with the build installed, and it is read-only. It reads the guard's lease file directly, because the guard's own `status` command can reap idle leases:

```sh
AD_SESSION=<agentDevice.session> .agents/skills/verify-baros/scripts/doctor.sh <pool-udid> "$APP"
```

It checks that the device is a booted iOS pool device that no other session holds, through either a storage-guard lease or an agent-device claim. It confirms the build is a Debug simulator build of `com.kevintatooles.LiftingLog.dev`. It also checks that the build matches the current checkout (`build.sh` saves a source stamp) and that every file in the installed bundle matches the build, including `Baros.debug.dylib`, where Debug code lives. Any `FAIL` line names the fix. Don't drive an app the doctor fails on: a stale install proves the old code.

### Busy devices

A device is busy when another session holds a storage-guard lease or an agent-device claim on it. The guard's `status` doesn't show claims, so `open` can fail with `DEVICE_IN_USE` on a device the guard calls free. `doctor.sh <udid>` checks both. It names the owning session, its worktree, and when it last ran a command.

A claim that blocks the device may be abandoned. T3 Code keeps a thread's claim until that thread runs `close`, even after the thread has finished, and the doctor can't tell the difference. A lease idle past the guard's limit, 10 minutes by default, doesn't block you unless a process such as `xcodebuild test` still drives the device. The doctor reports it as info, and the guard releases it on your next simulator call.

When the doctor fails on a lease or claim:

1. Run `doctor.sh` on the other iOS 27 slot, and use that slot if it's free. If both iOS 27 slots are busy, you may use the iOS 26 device for normal QA. Say so in the evidence.
2. If no slot is free, tell the user which session and worktree hold each device.

Never run `close`, `device release`, or `device_close` for a session you didn't open. Never shut down, erase, or install over another session's device.

## Drive

Every UI action goes through `"$AD"`, so the user can watch in the Device panel. Don't use `simctl` or `idb` for UI work in T3 Code. Those tools remain fine for builds, installs, logs, and test runners.

- **Find targets by accessibility identifier.** Baros sets stable IDs on nearly every control, such as `id=StartWorkoutButton`, `id=SetWeightField-0-0`, and `id=WorkoutHistoryButton-0`. The feature files list them. `snapshot -i` lists labels and `@eN` refs, but not identifiers. Read an element's ID, label, value, and rect with `get attrs`, or many at once with `snapshot -i --json`.
- **Act, then wait for the next control:** `"$AD" press id=StartBlankWorkoutButton`, then `"$AD" wait id=WorkoutTitle 5000`. Use `--settle` (which prints a UI diff) only on screens without a clock. The active workout's elapsed timer and rest timer tick constantly, so `--settle` always reports `not settled after 10000ms` there.
- **Quote IDs that contain spaces:** `"$AD" press 'id="ExercisePickerRow-Bench Press-Barbell"'`.
- **Tabs:** press a tab by its label, scoped to the tab bar: `"$AD" press 'role=button label=History' -s "Tab Bar"`. The labels are `Home`, `History`, and `Settings`. Without the scope, `label=History` can hit the back button on a pushed History screen, which has the same label. Don't rely on `id=HistoryTab`: it failed on iOS 26.4, where the system tab bar drops the SwiftUI IDs, and after some launches on iOS 27.2.
- **Scrolling the active workout:** its sheet ignores `swipe` and `scroll`, which report success but leave the tree unchanged. Pan it with `"$AD" gesture pan 200 600 0 -400 600` (use `0 400` to go up). Cards that are off screen aren't in the tree, so pan before you read `ExerciseHeader-N`. Other lists scroll with `"$AD" scroll down --until id=...`.
- **`find` taps.** `"$AD" find <text>` runs `click` on its match unless you name another action, so don't use it to check state.
- **Verify** with `wait id=...`, `wait text "..."`, `is exists id=...`, or `get attrs id=...`, which returns the identifier, label, and value. The labels carry the facts: a history set reads `Set 1, 185 pounds, 5 reps, RPE 8`. A screenshot alone verifies nothing. To check that something is gone, use `wait absent id=... 1000`: `is exists` on a missing element exits non-zero with `Selector did not match` instead of printing false.
- **Minimizing the active workout** is a drag on its sheet grabber, not a button. Prefer flows that finish or cancel the workout. When a recipe needs a minimized workout, take a screenshot, then drag from the grabber to near the bottom of the screen with `"$AD" gesture`. Check `"$AD" help gestures` for the shape.
- **Keyboard:** number fields raise a keyboard with a toolbar. `id=RPEToolbarButton` opens the RPE chips, and choosing a chip such as `id=RPEChip-8` closes the keyboard. `id=DismissKeyboardButton` closes the keyboard otherwise. Check `is exists` before pressing it, because it is gone once the keyboard is.

The full list of seed and failure-injection flags is in `BarosCore/Sources/BarosCore/Persistence/UITestFixtureSeeder.swift` and the `--uitest-` reads in `Baros/App/BarosApp.swift`. Run `grep -rhoE '"--uitest-[a-z0-9-]+"' Baros BarosCore/Sources` to list them.

## Evidence

Put proof in a run folder outside the repo, which cleanup never touches:

```sh
EVIDENCE=<scratchpad>/verify-baros/$(date +%Y%m%d-%H%M%S)-<feature>
mkdir -p "$EVIDENCE"
"$AD" screenshot "$EVIDENCE/01-<step>.png" --pixel-density 3
"$AD" snapshot -i > "$EVIDENCE/01-<step>.ax.txt"
"$AD" record start --scope device "$EVIDENCE/run.mp4" --hide-touches   # later: "$AD" record stop
```

`--hide-touches` skips the tap markers, which can take `record stop` over a minute to draw.

Proof standards:

- **Drive the real user path.** Tap the controls a user taps. Seeding the starting state with `--uitest-seed-*` is fine. Seeding the result you're trying to prove is not: to prove that saving a workout works, log the workout and save it, rather than seeding a completed one.
- **Capture the action and the resulting state.** Save a screenshot and accessibility tree before the key action and after it, not only the final screen.
- **Check side effects in a second view.** A saved workout must appear in History with the right set labels. A settings change must show on the screen that uses it. A deletion must leave History empty.
- **Name what was faked.** `--uitest-force-signed-out-auth` and `--uitest-sync-owner` replace Clerk and Convex. Evidence gathered with them doesn't prove sign-in or real sync. Say so, and use a real account flow when that is the claim.
- **Record the device and iOS version** with every artifact set, for example "iPhone 17 (iOS 27 slot 1), iOS 27.2". Write a `README.txt` in the run folder with the feature and sub-feature IDs, device, build stamp from `<derived-data>/baros-verify-source.txt` (it starts with the commit), what was faked, and the accessibility labels that prove the result.

### Light mode, text size, and iOS 26

A normal check runs in the baseline's dark mode, at the simulator's default text size, on an iOS 27 slot. Check the others only when the change calls for it, or when the user asks:

- **Light mode:** the change touches colors or appearance.
- **A larger text size:** the change touches layout or text that could be cut off or wrap.
- **iOS 26:** the change has code that behaves differently there, such as an `if #available` branch or an API that's new in iOS 27.

Skip them otherwise. For how to check each one, read [references/variants.md](references/variants.md).

## Cleanup

Kill only what you started. Leave the evidence folder alone. Do this as soon as each device's pass is done, not at the end of the task.

1. Restore any simulator-wide setting you changed (see [references/variants.md](references/variants.md)), and read it back.
2. `"$AD" close`: terminates the Baros session app and ends the agent-device session, which clears its claim on the device.
3. `device_close` with your `deviceId`, `hostId: "local"`, and `shutdown: true`. This removes the device from the Device panel and shuts it down.
4. In Claude Code or Codex, release your lease with `python3 ~/.claude/hooks/simulator-storage-guard.py release <your-session-id>` (in Claude Code, `$CLAUDE_CODE_SESSION_ID`). Release also shuts down only your own device.
5. Delete the derived-data folder if you don't need the build again. Never delete `$EVIDENCE`.

Don't erase the simulator or uninstall other apps, and don't kill `Simulator` or `xcodebuild` by process name. Leaving the Baros dev app installed is fine.

## Helpers

| Script | Use |
| --- | --- |
| `scripts/build.sh <derived-data-dir>` | Builds the Debug simulator app, saves a source stamp beside it (and refuses if the source changed mid-build), and prints only the `.app` path. |
| `scripts/doctor.sh <udid> [<app-path>]` | Read-only check of the device and, given an app, the build. The exit code is the number of failures. |
| `scripts/source-stamp.sh` | Prints `<HEAD> <hash of uncommitted app changes>`. `build.sh` and `doctor.sh` use it to detect a stale build. |

Run them from the repo root or by absolute path. They locate the repo through git.

## Keeping the map honest

When a feature's IDs, entry points, or flows change, update its file in `features/` in the same PR. `/pstack:maintain-verification-skill` reconciles the map with the app.
