# Settings and preferences

Settings holds the account row, training preferences (weight unit, RPE entry, rest timer), appearance, templates and the exercise library, privacy and data actions, and app info. Each preference changes what other screens show.

## Sub-features

- `settings-weight-unit` switches between Pounds and Kilograms, and set labels follow.
- `settings-rpe` turns RPE entry on and off in the active workout, and the choice persists across relaunch.
- `settings-appearance` chooses System, Light, or Dark with `AppAppearancePicker`.
- `settings-rest-timer` turns the rest timer on and off and sets its length.
- `settings-export` writes the workout history to a CSV file and opens the share sheet.
- `settings-skip-last-rest` turns off rest after an exercise's last set. It's off by default and shows only while the rest timer is on.
- `settings-apple-health` turns on **Save Workouts to Apple Health** (`SettingsAppleHealthToggle`) and asks for Health access.
- `settings-env-badge` shows the build environment badge (`SettingsEnvironmentBadge`) in Debug builds.

## How to get to it (user POV)

- Tab bar → `Settings`.

## Driving it with agent-device

Preconditions:

- A baseline launch. For `settings-weight-unit`, add `--launch-args=--uitest-seed-completed-bench-workout --launch-args="Unit Check"`.
- For `settings-rpe`, the launches are spelled out in its steps below. `--uitest-enable-rpe` and `--uitest-reset-rpe` both write the preference at every launch.

- **Open Settings.** Run `"$AD" press 'role=button label=Settings' -s "Tab Bar"` and `"$AD" wait id=SettingsEnvironmentBadge 5000`. Don't wait on the text `Settings`, because the tab bar already shows it.
- **Watch launches (Debug only).** Press `id=SettingsDeveloperDiagnosticsRow` and scroll to the bottom. Check `id=DeveloperDiagnosticsWatchLaunches` and the Copy Watch Launches button. A simulator with no prior launch shows “No launches yet.” Verifying the request, mirror, readiness and claim timings requires a paired iPhone and Watch.
- **Apple Health report (Debug only).** On the same screen, below Watch launches, `id=DeveloperDiagnosticsHealthReport` shows what the last recordings collected and the latest workouts Baros saved. The iOS 27.3 simulator measures a resting heart rate and resting energy during a workout, but almost no active energy, so real calories need an iPhone and Watch.
- **Apple Health added access.** On a simulator where an older build was given Health access, install a build that asks for more types and launch it with `Baros.AppleHealth.saveWorkouts` already on. The Health sheet opens on Home about a second later and lists only the new types. Tap inside it by coordinate, because its buttons reject selectors. After "Don't Allow", Settings must still show that workouts are saved. With a workout in progress it doesn't open until the workout is finished or discarded. It doesn't open again on the next launch.
- **Weight unit.** Press the `Kilograms` segment of `WeightUnitPicker`, using its ref from `snapshot -i`. Then run `"$AD" press 'role=button label=History' -s "Tab Bar"` and `"$AD" press id=WorkoutHistoryButton-0`. The `WorkoutHistorySetSummary-0-0` label now uses kilograms rather than `185 pounds`.
- **RPE off.** Launch the baseline with `--uitest-reset-rpe` in place of `--uitest-enable-rpe`. Start a blank workout with Bench Press as in [log-workout.md](./log-workout.md), then press `id=SetRepsField-0-0`. `"$AD" is exists id=DismissKeyboardButton` passes, and `"$AD" wait absent id=RPEToolbarButton 3000` passes.
- **RPE on.** Relaunch with the same arguments, which clears the in-memory workout. Open Settings and scroll until `id=SettingsRPEToggle` is visible with `"$AD" scroll down --settle`. `get attrs` shows value `0`. Press the toggle, and `get attrs` shows `1`. Start a blank workout with Bench Press and press `id=SetRepsField-0-0`, and `"$AD" wait id=RPEToolbarButton 3000` passes.
- **RPE persists.** Relaunch with the baseline minus **both** `--uitest-enable-rpe` and `--uitest-reset-rpe`. Either flag overwrites the stored choice at launch. Settings → `id=SettingsRPEToggle` still shows value `1`.
- **Skip rest after last set.** On a baseline launch, open Settings and scroll until `id=SettingsRPEToggle` is visible. `get attrs id=SettingsSkipRestAfterLastSetToggle` shows value `0`. Tap the switch at the row's right edge by coordinate, because pressing the ID taps the middle of the row and changes nothing. `get attrs` then shows `1`. Start a blank workout with Bench Press as in [log-workout.md](./log-workout.md) and press `id=AddSetButton-0`. Check off set 1 and `id=RestTimerValue` appears. Check off set 2, the last one, and `"$AD" wait absent id=RestTimerValue 3000` passes. Add two more sets and check off set 3, and rest starts again. With the switch off, set 2 starts rest too. An in-memory launch doesn't save this choice, so `BarosTests/RestTimerTests` covers relaunch.
- **Appearance.** Change `AppAppearancePicker` to Dark, then screenshot Home. The background and text invert compared with Light.
- **Export.** Launch with a completed-workout seed, open Settings, scroll to `id=ExportWorkoutHistoryButton` and press it. The share sheet opens with `baros-workout-history-<date>.csv`. Without a completed workout, an alert says `No Workout History`. The row is disabled and reads `Exporting Workout History…` while the file is written, which is too quick to see with the seeds. Leaving Settings or changing account cancels the export.
- **Proof.** Capture Settings before and after the change, plus the second screen that reflects it, whether that's History labels, the RPE toolbar, or Home's appearance.

## Gotchas

- Settings is a long list. Rows below the fold need `scroll down` before `press`. The UI tests swipe up to five times.
- Toggles report their state in `value` (`0` or `1`). Read it with `get attrs` rather than judging the switch color.
- Preferences live in two places. The weight unit belongs to the synced settings record in the workout store, so the in-memory store resets it on every launch. A unit change can't be proven across relaunch without the disk store. RPE, appearance, picker sort, and the home ring live in `UserDefaults` and survive relaunch, which is why the baseline resets them.
- `--uitest-sync-owner issuer|ui_owner` makes edits record a fake sync request (`UITestSyncRequestCount-1`). That proves a sync was requested, not that it reached Convex.
