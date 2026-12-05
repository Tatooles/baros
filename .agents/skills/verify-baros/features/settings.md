# Settings and preferences

Settings holds the account row, training preferences (weight unit, RPE entry, rest timer), appearance, templates and the exercise library, privacy and data actions, and app info. Each preference changes what other screens show.

## Sub-features

- `settings-weight-unit` switches between Pounds and Kilograms, and set labels follow.
- `settings-rpe` turns RPE entry on and off in the active workout, and the choice persists across relaunch.
- `settings-appearance` chooses System, Light, or Dark with `AppAppearancePicker`.
- `settings-rest-timer` turns the rest timer on and off and sets its length.
- `settings-env-badge` shows the build environment badge (`SettingsEnvironmentBadge`) in Debug builds.

## How to get to it (user POV)

- Tab bar → `Settings`.

## Driving it with agent-device

Preconditions:

- A baseline launch. For `settings-weight-unit`, add `--launch-args=--uitest-seed-completed-bench-workout --launch-args="Unit Check"`.
- For `settings-rpe`, replace `--uitest-enable-rpe` in the baseline with `--uitest-reset-rpe`, so the RPE preference starts unset.

- **Open Settings.** Run `"$AD" press id=SettingsTab`, then `"$AD" wait text "Settings" 5000` and `"$AD" is exists id=SettingsEnvironmentBadge`.
- **Weight unit.** Press the `Kilograms` segment of `WeightUnitPicker`, using its ref from `snapshot -i`. Then run `"$AD" press id=HistoryTab` and `"$AD" press id=WorkoutHistoryButton-0`. The `WorkoutHistorySetSummary-0-0` label now uses kilograms rather than `185 pounds`.
- **RPE off and on.** Scroll until `id=SettingsRPEToggle` is visible with `"$AD" scroll down --settle`. `get attrs` shows value `0` or `1`. Start a blank workout with Bench Press and tap `SetRepsField-0-0`. `RPEToolbarButton` is present only when the toggle is `1`. Relaunch without the reset argument, and the toggle keeps its value.
- **Appearance.** Change `AppAppearancePicker` to Dark, then screenshot Home. The background and text invert compared with Light.
- **Proof.** Capture Settings before and after the change, plus the second screen that reflects it, whether that's History labels, the RPE toolbar, or Home's appearance.

## Gotchas

- Settings is a long list. Rows below the fold need `scroll down` before `press`. The UI tests swipe up to five times.
- Toggles report their state in `value` (`0` or `1`). Read it with `get attrs` rather than judging the switch color.
- Preferences live in two places. The weight unit belongs to the synced settings record in the workout store, so the in-memory store resets it on every launch. A unit change can't be proven across relaunch without the disk store. RPE, appearance, picker sort, and the home ring live in `UserDefaults` and survive relaunch, which is why the baseline resets them.
- `--uitest-sync-owner issuer|ui_owner` makes edits record a fake sync request (`UITestSyncRequestCount-1`). That proves a sync was requested, not that it reached Convex.
