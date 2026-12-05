---
name: verify-baros
description: Drive the real Baros iPhone app on a pool iOS Simulator to prove a change works the way a user meets it, and capture screenshot and accessibility-tree evidence. Use when verifying a UI or behavior change in the running app, collecting PR before/after evidence, or reproducing a bug by hand, rather than writing or running XCTest.
---

# Verify Baros

Baros is a SwiftUI iPhone workout tracker. The surface is the iOS app; there is no web UI, and the Convex backend and support site are out of scope here. You drive the Debug build on a shared pool simulator with the T3 device tools' `agent-device` CLI, seed state with the app's own `--uitest-*` launch arguments, and prove behavior through the accessibility tree plus screenshots.

Start with [features/README.md](features/README.md): it indexes the feature recipes and the baseline every recipe assumes.

## Rules that protect other sessions

- Use only devices in `~/.claude/simulator-pool.json`, by UUID. Never create, clone, or erase a simulator, and never install a runtime. Use an iOS 27 slot for normal QA; the iOS 26 device is the minimum-OS check. Skip the watchOS device.
- One device per session. A device is busy if either of two separate systems holds it: a storage-guard lease (`python3 ~/.claude/hooks/simulator-storage-guard.py status`) or an agent-device claim, which T3 threads of any provider take on `open`. `doctor.sh <udid>` checks both. If another session holds it, pick a free slot or wait, as described in [Busy devices](#busy-devices). Don't install over another session's app.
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

2. **Open a pool device** in T3 Code. First pick a free slot: `.agents/skills/verify-baros/scripts/doctor.sh <pool-udid>` with no app path checks only who holds the device, and prints `doctor: ready` when it's free. Then call `device_list`, and `device_open` with `hostId: "local"` and the pool UUID. It boots the simulator, shows it in the user's Device panel, and returns `agentDevice.command`. Call that path `AD` below; it is pinned to the device and session, so it takes no `--udid` or `--session`. In Claude Code and Codex, the storage hook reserves the device on your first simulator call.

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

Run this after Launch step 3 (install) and before driving, and again whenever anything looks off. With an app path, it needs a booted device with the build installed. Without one, it checks only whether the device is free, as in Launch step 2. It is read-only. It reads the guard's lease file directly, because the guard's own `status` command can reap idle leases:

```sh
.agents/skills/verify-baros/scripts/doctor.sh <pool-udid> "$APP"
```

It checks that the device is a booted iOS pool device that no other session holds, through either a storage-guard lease or an agent-device claim. A lease is yours when the agent process that ran the doctor holds it. It confirms the build is a Debug simulator build of `com.kevintatooles.LiftingLog.dev`, and that the build matches the checkout it came from (`build.sh` saves a source stamp). Finally, it checks that every file in the installed bundle matches the build, including `Baros.debug.dylib`, where Debug code lives. Any `FAIL` line names the fix. Don't drive an app the doctor fails on: a stale install proves the old code.

### Busy devices

`open` fails with `DEVICE_IN_USE` when another agent-device session claims the device. The storage guard doesn't see these claims, so `simulator-storage-guard.py status` can show a device as free while `open` refuses it. `doctor.sh <udid>` reads the claim files with agent-device's `device status`, which doesn't touch the daemon. It prints the owning session, its worktree, and how long ago it last ran a command.

The doctor can't tell an abandoned session from an active one. T3 Code's long-lived daemon owns every T3 session's claim, so agent-device reports a claim as `live` until that thread runs `close`, even after the thread has finished. Claims are only `stale` when the daemon itself has died. Then agent-device reclaims the device on the next `open`. The idle time and a deleted worktree are hints, not proof.

When the doctor fails on a claim or lease:

1. Pick another slot. Run `doctor.sh` on the other iOS 27 slot. If both iOS 27 slots are taken, normal QA may use the iOS 26 device; say so in the evidence.
2. Or wait. `"$AD" open com.kevintatooles.LiftingLog.dev --wait 600000 ...` blocks up to 10 minutes for the claim to clear, then fails with `DEVICE_IN_USE` naming the owner. Storage-guard leases idle for 10 minutes are released automatically.
3. If it stays held, tell the user which session and worktree hold it, and let them close it.

Never run `close`, `device release`, or `device_close` for a session you didn't open, and never shut down, erase, or reinstall over that device.

## Drive

Every UI action goes through `"$AD"`, so the user can watch in the Device panel. Don't use `simctl`, `idb`, or XcodeBuildMCP taps for UI work in T3 Code. Those tools remain fine for builds, installs, logs, and test runners.

- **Find targets by accessibility identifier.** Baros sets stable IDs on nearly every control, such as `id=StartWorkoutButton`, `id=SetWeightField-0-0`, and `id=WorkoutHistoryButton-0`. The feature files list them. Use `snapshot -i` to see the IDs and `@eN` refs on the current screen.
- **Act, then wait for the next control:** `"$AD" press id=StartBlankWorkoutButton`, then `"$AD" wait id=WorkoutTitle 5000`. Use `--settle` (which prints a UI diff) only on screens without a clock. The active workout's elapsed timer and rest timer tick constantly, so `--settle` always reports `not settled after 10000ms` there.
- **Quote IDs that contain spaces:** `"$AD" press 'id="ExercisePickerRow-Bench Press-Barbell"'`.
- **Tabs:** press a tab by its label, scoped to the tab bar: `"$AD" press 'role=button label=History' -s "Tab Bar"`. The labels are `Home`, `History`, and `Settings`. Without the scope, `label=History` can hit the back button on a pushed History screen, which has the same label. Don't rely on `id=HistoryTab`: it matched on iOS 27.2 but not on iOS 26.4, where the system tab bar drops the SwiftUI IDs.
- **Verify** with `wait id=...`, `wait text "..."`, `is exists id=...`, or `get attrs id=...`, which returns the identifier, label, and value. The labels carry the facts: a history set reads `Set 1, 185 pounds, 5 reps, RPE 8`. A screenshot alone verifies nothing.
- **Minimizing the active workout** is a drag on its sheet grabber, not a button. Prefer flows that finish or cancel the workout. When a recipe needs a minimized workout, take a screenshot, then drag from the grabber to near the bottom of the screen with `"$AD" gesture`. Check `"$AD" help gestures` for the shape.
- **Keyboard:** number fields raise a keyboard with a toolbar. `id=RPEToolbarButton` opens the RPE chips, and choosing a chip such as `id=RPEChip-8` closes the keyboard. `id=DismissKeyboardButton` closes the keyboard otherwise. Check `is exists` before pressing it, because it is gone once the keyboard is.
- **The keyboard toolbar moves while the keyboard rises.** A press right after `fill` can land where the toolbar was a moment ago and do nothing. Wait for the control the press should reveal, and press once more if it doesn't appear: `"$AD" press id=RPEToolbarButton; "$AD" wait id=RPEChip-8 2000 || { "$AD" press id=RPEToolbarButton; "$AD" wait id=RPEChip-8 5000; }`.

The full list of seed and failure-injection flags is in `BarosCore/Sources/BarosCore/Persistence/UITestFixtureSeeder.swift` and the `--uitest-` reads in `Baros/App/BarosApp.swift`. Run `grep -rhoE '"--uitest-[a-z0-9-]+"' Baros BarosCore/Sources` to list them.

## Evidence

Put proof in a run folder outside the repo, which cleanup never touches:

```sh
EVIDENCE=<scratchpad>/verify-baros/$(date +%Y%m%d-%H%M%S)-<feature>
mkdir -p "$EVIDENCE"
"$AD" screenshot "$EVIDENCE/01-<step>.png" --pixel-density 3
"$AD" snapshot -i > "$EVIDENCE/01-<step>.ax.txt"
```

Proof standards:

- **Drive the real user path.** Tap the controls a user taps. Seeding the starting state with `--uitest-seed-*` is fine. Seeding the result you're trying to prove is not: to prove that saving a workout works, log the workout and save it, rather than seeding a completed one.
- **Capture the action and the resulting state.** Save a screenshot and accessibility tree before the key action and after it, not only the final screen.
- **Check side effects in a second view.** A saved workout must appear in History with the right set labels. A settings change must show on the screen that uses it. A deletion must leave History empty.
- **Name what was faked.** `--uitest-force-signed-out-auth` and `--uitest-sync-owner` replace Clerk and Convex. Evidence gathered with them doesn't prove sign-in or real sync. Say so, and use a real account flow when that is the claim.
- **Record the device and iOS version** with every artifact set, for example "iPhone 17 (iOS 27 slot 1), iOS 27.2". Write a `README.txt` in the run folder with the feature and sub-feature IDs, device, build stamp from `<derived-data>/baros-verify-source.txt` (it starts with the commit), what was faked, and the accessibility labels that prove the result. PR evidence needs the device and version, and the screenshots go to GitHub, never into the repo.

### Before and after

A UI change needs the same steps captured on the code before the branch and on the branch itself, on one device with the same launch arguments. Build the "before" side in its own worktree and derived-data folder, so this checkout and its build stay untouched:

```sh
S=.agents/skills/verify-baros/scripts
BASE="$("$S/base-worktree.sh" <scratchpad>/baros-base)"   # merge base of HEAD and origin/main
BEFORE_APP="$("$S/build.sh" <scratchpad>/dd-before "$BASE")"
AFTER_APP="$("$S/build.sh" <scratchpad>/dd-after)"
RUN=<scratchpad>/verify-baros/$(date +%Y%m%d-%H%M%S)-<feature>-before-after
```

`build.sh` from this checkout builds either side, even when the base predates the skill.

1. Put the recipe's commands in a scratch script that takes `$AD` and an output folder, so both sides run identical steps.
2. **Before:** `"$AD" install com.kevintatooles.LiftingLog.dev "$BEFORE_APP"`, then `"$S/doctor.sh" <udid> "$BEFORE_APP"`. The doctor compares the build with the checkout it came from. Run the script into `"$RUN/before-$(cut -d' ' -f1 <scratchpad>/dd-before/baros-verify-source.txt)"`.
3. **After:** install `"$AFTER_APP"`, run the doctor, and run the same script into `"$RUN/after-<its commit>"` from `dd-after`.
4. In the run's `README.txt`, give each side's full source stamp. The second field is a hash of uncommitted app changes. `da39a3ee5e6b` means there were none; any other value means the build includes uncommitted work, so say that.
5. Remove the worktree when you're done: `git worktree remove --force "$BASE"`. If the scratchpad was already cleared, run `git worktree prune` instead.

If the base build lacks a launch argument or ID that the recipe uses, the "before" run stops at that step. Report the failure as part of the comparison rather than dropping the step from the "after" run.

### Recordings

Motion, timing, gestures, and navigation need a short screen recording:

```sh
"$AD" record start --scope device "$EVIDENCE/run.mp4" --hide-touches
# drive the flow
"$AD" record stop
.agents/skills/verify-baros/scripts/prepare-video.sh "$EVIDENCE/run.mp4"
"$AD" record contact-sheet "$EVIDENCE/run.mp4" --out "$EVIDENCE/run-sheet.png"
```

- **Always run `prepare-video.sh`.** Raw simulator recordings are full resolution, so length alone doesn't keep them small. On an iPhone 18 Pro, a 26-second log-workout run made a 14.6 MB MP4, and a 92-second run made 14.9 MB. Both were over GitHub's 10 MB limit. Keep clips short anyway, to show only the behavior in question.
- **`--hide-touches`** skips the touch-dot overlay. Without it, `record stop` on the 92-second run spent 70 seconds on the overlay, then printed `Overlay warning` and returned the raw video. Leave the flag off only when the taps themselves are the point. Per `help record`, a lower `--fps` speeds up the overlay.
- **`prepare-video.sh`** writes `run-pr.mp4` and `run.gif` beside the input, each under 9 MB. This Mac has no ffmpeg, so it uses `avconvert`, which ships with macOS, and `video-to-gif.swift` (AVFoundation and ImageIO). It stepped the 26-second clip down to a 6.2 MB MP4 and a 1.0 MB, 360-pixel GIF at 5 fps.
- **`record contact-sheet`** decodes the frames where the screen changed into one PNG labeled with timestamps. Read it to confirm the recording shows what you claim before you upload it. To make a screenshot smaller, run `sips -Z 500 in.png --out small.png`.

### Uploading to the PR

GitHub hosts files as `user-attachments` only when you drag them into the PR description or a comment in the web editor. Use that when you're driving a browser signed in to github.com. Otherwise, or when that upload fails, put them in a secret gist, as past Baros PRs have done:

```sh
.agents/skills/verify-baros/scripts/pr-evidence.sh upload "PR #<n> evidence" <files>...
```

It prints an `<img>` tag or link for each file, pinned to the gist commit. Paste them into the PR's Evidence section with `gh pr edit <n> --body-file <file>`. Gists are flat, so give files unique names first, such as `before-02-set-filled.png` and `after-02-set-filled.png`. Images and GIFs from a gist render inline. An MP4 shows only as a link, because GitHub plays inline only the videos it hosts, so pair each MP4 with its GIF.

Then confirm the evidence renders:

```sh
.agents/skills/verify-baros/scripts/pr-evidence.sh check <n>
```

This reads the PR body as GitHub's Markdown renderer outputs it, so a broken tag or table drops its images. It then fetches every image the rendered body references. Any image that isn't a `200` image response fails.

### Appearance and text size

Pool simulators are shared, so change the app before the simulator. Use these in order:

1. **The app's own appearance setting.** Go to Settings, run `"$AD" scroll down` until `id=AppAppearancePicker` exists, press it, then press `label=Light`, `label=Dark`, or `label=System`. `get attrs id=AppAppearancePicker` reads the choice from `"value"`. After the baseline's `--uitest-reset-app-appearance`, Baros is Dark, so Light is the variant to capture. The choice survives relaunch. Restore it with a baseline relaunch, which resets it, and confirm the value reads `Dark` again.
2. **Per-launch overrides**, which last only for that launch:
   - `--uitest-accessibility-dynamic-type` forces accessibility size 3 on the app shell.
   - `--uitest-reduce-motion` makes the rest timer behave as if Reduce Motion were on.
   - `--uitest-inspect-app-appearance` adds a `UITestAppAppearance` element whose value reads `<choice>, <icon>, <effective scheme>`.
3. **Simulator-wide settings,** only when the claim is about following the system, such as the `System` appearance or a text size other than accessibility 3. These persist for every later session on the device, so:
   - Read the current values first. `"$AD" settings text-size` prints something like `Text size is large`. agent-device can't read appearance, so use the read-only `xcrun simctl ui <udid> appearance`. The doctor prints both values.
   - Change them with `"$AD" settings text-size accessibility-large` or `"$AD" settings appearance dark`. Then relaunch with `open --relaunch`, because a running app adopts a new text size only at its next configuration change.
   - Before Cleanup, set each value back with `"$AD" settings text-size <original>` and `"$AD" settings appearance <original>`. Read them again, and write the original and restored values in `README.txt`.

The pool's normal values are text size `large` and appearance `light`. If the doctor shows something else, another session left it. Mention it, but don't change it. Never run `settings reset-keychain`, which wipes every app's keychain on the device, and never change another app's permissions.

### Minimum-OS pass

Baros's deployment target is iOS 26, and the pool's iPhone 17 Pro (iOS 26 minimum), `51E510C9-BCF0-4DF4-B137-C6C492802064`, covers it. When a change touches layout, navigation, or a system API, do a short pass there after the iOS 27 pass:

1. Release your iOS 27 slot first, following Cleanup, because a session gets one device at a time. Then run `doctor.sh 51E510C9-BCF0-4DF4-B137-C6C492802064` and `device_open` it.
2. Install the same `$APP`. The arm64 simulator build runs on both runtimes. Run the doctor with the app.
3. Run the changed flow's recipe at baseline, then capture one Home screenshot launched with `--uitest-accessibility-dynamic-type`.
4. Report it separately, such as "iPhone 17 Pro (iOS 26 minimum), iOS 26.4". Then release the device.

## Cleanup

Kill only what you started. Leave the evidence folder alone. Do this as soon as each device's pass is done, not at the end of the task.

1. Restore any simulator-wide setting you changed (see [Appearance and text size](#appearance-and-text-size)), and read it back.
2. `"$AD" close`: terminates the Baros session app and ends the agent-device session, which clears its claim on the device.
3. `device_close` with your `deviceId`, `hostId: "local"`, and `shutdown: true`. This removes the device from the Device panel and shuts it down.
4. In Claude Code or Codex, release your lease with `python3 ~/.claude/hooks/simulator-storage-guard.py release <your-session-id>` (in Claude Code, `$CLAUDE_CODE_SESSION_ID`). Release also shuts down only your own device.
5. Delete the derived-data folders if you don't need the builds again, and remove any `base-worktree.sh` worktree. Never delete `$EVIDENCE`.

Don't erase the simulator or uninstall other apps, and don't kill `Simulator` or `xcodebuild` by process name. Leaving the Baros dev app installed is fine.

## Helpers

| Script | Use |
| --- | --- |
| `scripts/build.sh <derived-data-dir> [<checkout>]` | Builds the Debug simulator app from this checkout or another one, saves a source stamp beside it (and refuses if the source changed mid-build), and prints only the `.app` path. |
| `scripts/doctor.sh <udid> [<app-path>]` | Read-only readiness check. Without an app, it checks only whether the device is free. With one, run it after install. The exit code is the number of failures. |
| `scripts/source-stamp.sh [<checkout>]` | Prints `<HEAD> <hash of uncommitted app changes>`. `build.sh` and `doctor.sh` use it to detect a stale build. |
| `scripts/base-worktree.sh <dir> [<ref>]` | Checks out the merge base of HEAD and `<ref>` (default `origin/main`) as a detached worktree for a "before" build, and prints its path last. |
| `scripts/prepare-video.sh <recording.mp4>` | Writes a PR-sized `-pr.mp4` and `.gif` under 9 MB each, with no ffmpeg. |
| `scripts/video-to-gif.swift <in.mp4> <out.gif> [fps] [width]` | The GIF encoder `prepare-video.sh` calls. Run it with `swift` to choose a frame rate or width. |
| `scripts/pr-evidence.sh upload <title> <files>...` / `check <pr>` | Hosts evidence in a secret gist and prints Markdown, or confirms a PR's images render. |

Run them from the repo root or by absolute path. They locate the repo through git.

## Keeping the map honest

When a feature's IDs, entry points, or flows change, update its file in `features/` in the same PR. `/pstack:maintain-verification-skill` reconciles the map with the app.
