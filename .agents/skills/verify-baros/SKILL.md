---
name: verify-baros
description: Drive the real Baros iPhone app on a pool iOS Simulator to prove a change works the way a user meets it, and capture screenshot and accessibility-tree evidence. Use when verifying a UI or behavior change in the running app, collecting PR before/after evidence, or reproducing a bug by hand, rather than writing or running XCTest.
---

# Verify Baros

Baros is a SwiftUI iPhone workout tracker. The surface is the iOS app; there is no web UI, and the Convex backend and support site are out of scope here. You drive the Debug build on a shared pool simulator with the T3 device tools' `agent-device` CLI, seed state with the app's own `--uitest-*` launch arguments, and prove behavior through the accessibility tree plus screenshots.

Start with [features/README.md](features/README.md): it indexes the feature recipes and the baseline every recipe assumes.

## Rules that protect other sessions

- Use only devices in `~/.claude/simulator-pool.json`, by UUID. Never create, clone, or erase a simulator, and never install a runtime. Use an iOS 27 slot for normal QA; the iOS 26 device is the minimum-OS check. Skip the watchOS device.
- One device per session. If `python3 ~/.claude/hooks/simulator-storage-guard.py status` shows a lease on a device by another session, pick a free slot or wait. Don't install over another session's app.
- Keep build output in your scratchpad or agent worktree, never in the repo.
- Launch with `--uitest-in-memory-store` unless a recipe says otherwise. The in-memory store starts empty on every launch and never touches the simulator's saved Baros data, so two runs can't corrupt each other or a person's state. Two agents can't share one simulator, though: the device lease is the isolation boundary.

## Launch

1. **Build** the Debug app. A cold build takes several minutes, and a warm rebuild about 20 seconds. The script prints the `.app` path last:

   ```sh
   APP="$(.agents/skills/verify-baros/scripts/build.sh <scratchpad>/baros-dd | tail -1)"
   ```

   Debug matters: the `--uitest-*` flags are compiled out of Release. Use the script, not the README's generic simulator build. That command builds x86_64 too and fails to link, because the ConvexMobile xcframework has no x86_64 simulator slice. The script builds only the host architecture.

2. **Open a pool device** in T3 Code: `device_list`, then `device_open` with `hostId: "local"` and the pool UUID. It boots the simulator, shows it in the user's Device panel, and returns `agentDevice.command`. Call that path `AD` below; it is pinned to the device and session, so it takes no `--udid` or `--session`. In Claude Code, the storage hook reserves the device on your first simulator call.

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

Run this first, and again whenever anything looks off. It is read-only:

```sh
.agents/skills/verify-baros/scripts/doctor.sh <pool-udid> "$APP"
```

It checks that the device is a booted pool device, prints its lease, and confirms the build is a Debug simulator build of `com.kevintatooles.LiftingLog.dev`. It also checks that the build matches the current checkout (`build.sh` saves a source stamp) and that the installed binary is that build. Any `FAIL` line names the fix. Don't drive an app the doctor fails on: a stale install proves the old code.

## Drive

Every UI action goes through `"$AD"`, so the user can watch in the Device panel. Don't use `simctl`, `idb`, or XcodeBuildMCP taps for UI work in T3 Code. Those tools remain fine for builds, installs, logs, and test runners.

- **Find targets by accessibility identifier.** Baros sets stable IDs on nearly every control, such as `id=StartWorkoutButton`, `id=SetWeightField-0-0`, and `id=WorkoutHistoryButton-0`. The feature files list them. Use `snapshot -i` to see the IDs and `@eN` refs on the current screen.
- **Act, then wait for the next control:** `"$AD" press id=StartBlankWorkoutButton`, then `"$AD" wait id=WorkoutTitle 5000`. Use `--settle` (which prints a UI diff) only on screens without a clock. The active workout's elapsed timer and rest timer tick constantly, so `--settle` always reports `not settled after 10000ms` there.
- **Quote IDs that contain spaces:** `"$AD" press 'id="ExercisePickerRow-Bench Press-Barbell"'`.
- **Tabs:** press them by ID: `id=HomeTab`, `id=HistoryTab`, `id=SettingsTab`. Never press by label. On a pushed History screen the back button is also labeled `History`, so `label=History` can hit it. The UI tests note that the system tab bar can drop SwiftUI IDs on some layouts. If `is exists id=HistoryTab` fails, `snapshot -i` and press the `@eN` ref listed under `[tab-bar]`.
- **Verify** with `wait id=...`, `wait text "..."`, `is exists id=...`, or `get attrs id=...`, which returns the identifier, label, and value. The labels carry the facts: a history set reads `Set 1, 185 pounds, 5 reps, RPE 8`. A screenshot alone verifies nothing.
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
"$AD" record start --scope device "$EVIDENCE/run.mp4"   # and later: "$AD" record stop
```

Proof standards:

- **Drive the real user path.** Tap the controls a user taps. Seeding the starting state with `--uitest-seed-*` is fine. Seeding the result you're trying to prove is not: to prove that saving a workout works, log the workout and save it, rather than seeding a completed one.
- **Capture the action and the resulting state.** Save a screenshot and accessibility tree before the key action and after it, not only the final screen.
- **Check side effects in a second view.** A saved workout must appear in History with the right set labels. A settings change must show on the screen that uses it. A deletion must leave History empty.
- **Name what was faked.** `--uitest-force-signed-out-auth` and `--uitest-sync-owner` replace Clerk and Convex. Evidence gathered with them doesn't prove sign-in or real sync. Say so, and use a real account flow when that is the claim.
- **Record the device and iOS version** with every artifact set, for example "iPhone 17 (iOS 27 slot 1), iOS 27.2". Write a `README.txt` in the run folder with the feature and sub-feature IDs, device, build stamp (`<derived-data>/baros-verify-source.txt`), what was faked, and the accessibility labels that prove the result. PR evidence needs the device and version, and the screenshots go to GitHub, never into the repo.

## Cleanup

Kill only what you started. Leave the evidence folder alone.

1. `"$AD" close`: terminates the Baros session app and ends the agent-device session.
2. `device_close` with your `deviceId`, `hostId: "local"`, and `shutdown: true`. This removes the device from the Device panel and shuts it down.
3. In Claude Code, release your lease with `python3 ~/.claude/hooks/simulator-storage-guard.py release <your-session-id>`. Release also shuts down only your own device.
4. Delete the derived-data folder if you don't need the build again. Never delete `$EVIDENCE`.

Don't erase the simulator or uninstall other apps, and don't kill `Simulator` or `xcodebuild` by process name. Leaving the Baros dev app installed is fine.

## Helpers

| Script | Use |
| --- | --- |
| `scripts/build.sh <derived-data-dir>` | Builds the Debug simulator app, saves a source stamp beside it, and prints the `.app` path last. |
| `scripts/doctor.sh <udid> <app-path>` | Read-only readiness check; exit code is the number of failures. |
| `scripts/source-stamp.sh` | Prints `<HEAD> <hash of uncommitted app changes>`. `build.sh` and `doctor.sh` use it to detect a stale build. |

Run them from the repo root or by absolute path. They locate the repo through git.

## Keeping the map honest

When a feature's IDs, entry points, or flows change, update its file in `features/` in the same PR. `/pstack:maintain-verification-skill` reconciles the map with the app.
