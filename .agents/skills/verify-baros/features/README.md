# Baros verification map

This directory is the maintained source for verifying Baros's user-facing behavior. Read this index before driving the app, then follow the matching feature file as the recipe. `../SKILL.md` covers how to build, launch, and clean up.

## Baseline preconditions

- Doctor passes: `scripts/doctor.sh <pool-udid> "$APP"` prints `doctor: ready`.
- The app was launched with `--relaunch` and the baseline arguments in SKILL.md → Launch: an in-memory store, signed-out auth, and first-run, appearance, picker-sort, home-ring, and reminder resets, with RPE on.
- Home is ready: `"$AD" wait id=HomeTitle 15000` passes and Home shows `No workouts yet.` unless the recipe seeds workouts.
- `$AD` is the `agent-device` path that `device_open` returned for your leased pool device.
- Never drive a device or app instance that this run didn't open.

## Driving conventions

- Start every recipe from a fresh baseline launch, plus that recipe's extra `--launch-args`. Relaunching with the in-memory store resets all data, so recipes need no data cleanup.
- Find targets by accessibility identifier (`id=...`), then by label. Use coordinates only for gestures that have no element to target: the sheet-grabber drag, a swipe to reveal a row's Remove, `gesture pan` on the active workout sheet, and the pull-down that reveals a list's hidden search field.
- Press tabs scoped to the tab bar: `"$AD" press 'role=button label=History' -s "Tab Bar"`. The labels are `Home`, `History`, and `Settings`. A bare label can hit a back button with the same name.
- On the active workout screen, press and then `wait` for the next control. `--settle` never settles there because of the ticking timer.
- Treat every command as literal, and keep quotes around IDs that contain spaces.

## Proof and skip reporting

- Capture a screenshot (`--pixel-density 3`) and a `snapshot -i` tree before and after the key action.
- Prove results through accessibility labels read with `get attrs`, such as `Set 1, 185 pounds, 5 reps, RPE 8`, not through pixels alone.
- Show a saved change in a second view: History for a logged workout, or the affected screen for a setting.
- Record the feature and sub-feature IDs, the entry point used, the device, and the iOS version in the run folder's `README.txt`.
- Report a path you couldn't reach with the command you ran and the precondition that was missing. Don't report a skipped entry point as verified through a different one.
- Say what was faked. Signed-out auth and `--uitest-sync-owner` replace Clerk and Convex.

## Feature entry contract

Each feature file starts with an H1 title and one paragraph describing the user-visible behavior. It then has exactly four H2 sections, in this order:

1. `Sub-features`: short IDs, one line per behavior.
2. `How to get to it (user POV)`: every entry point a user has.
3. `Driving it with agent-device`: starts with `Preconditions:`, then labeled bullets that pair each user action with an exact command and the result to observe.
4. `Gotchas`: traps that waste or invalidate a run.

## Features

| Feature | Covers | Last driven with agent-device |
| --- | --- | --- |
| [Log a workout](./log-workout.md) | Blank workout, add exercise, set entry with RPE, finish and save, History check | 2026-12-05, iPhone 17 (iOS 27 slot 1), iOS 27.2 |
| [Workout history](./workout-history.md) | Workout list, detail, exercise mode, edit a completed workout | Not yet. IDs come from the passing `BarosUITests` |
| [Templates](./templates.md) | Create a template, start from it, save a workout as one | Not yet. IDs come from the passing `BarosUITests` |
| [Settings and preferences](./settings.md) | Weight unit, RPE toggle, appearance, environment badge | Not yet. IDs come from the passing `BarosUITests` |
| [Delete local data](./delete-local-data.md) | Signed-out local reset, a data-safety flow | 2026-12-05 (`reset-confirm-gate`, `reset-success`), iPhone 17 (iOS 27 slot 1), iOS 27.2 |
| [Edit a workout and its supersets](./edit-workout.md) | Menu link and unlink, the Edit Workout sheet (joints, Undo, swipe to remove, grip reorder, add, save and cancel), and add, swap, or remove on a completed workout | 2026-12-05, iPhone 17 (iOS 27 slot 1), iOS 27.2. Re-driven 2026-12-10 on iPhone 18 Pro (iOS 27 slim slot 1), iOS 27.2 |
| [Exercise picker and library](./exercise-picker.md) | Multi-select, sort, bottom search, Add as Superset, create from a search with no match, swap, cancel, and the Settings exercise library | 2026-12-05, iPhone 17 (iOS 27 slot 1), iOS 27.2. Picker steps re-driven 2026-12-10 on iPhone 18 Pro (iOS 27 slim slot 1), iOS 27.2 |

When you first drive a "Not yet" recipe, fix whatever it gets wrong and fill in the date and device.
