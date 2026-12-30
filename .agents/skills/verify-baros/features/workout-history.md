# Workout history

History lists completed workouts newest first and opens each into a detail view of its exercises and sets. A segmented control switches to per-exercise history, and a completed workout can be edited afterward.

## Sub-features

- `history-list` lists completed workouts with date, title, duration, and exercise and set counts.
- `history-detail` shows one workout's heading, summary, and each set's weight, reps, and RPE.
- `history-exercises` switches to Exercises mode and opens one exercise's history across workouts.
- `history-edit` edits a completed workout's sets and saves the change.
- `history-search` filters the list with the History search field.

## How to get to it (user POV)

- Tab bar → `History`.
- Home → a past-workout entry in `Start from`, then the review screen.

## Driving it with agent-device

Preconditions:

- A baseline launch plus `--launch-args=--uitest-seed-completed-bench-workout --launch-args="Push Day"`. This seeds one completed Bench Press workout, with set 1 at 185 lb × 5 and RPE 8.
- To get two workouts, repeat the pair with a second title. Both get the same default start time, so their list order isn't guaranteed. Find each one by the title in its `WorkoutHistoryButton-<n>` label, not by index.

- **Open History.** Run `"$AD" press 'role=button label=History' -s "Tab Bar"` and `"$AD" wait id=WorkoutHistoryButton-0 8000`. The navigation bar reads `History` and a search field is present. `get attrs id=WorkoutHistoryButton-0` shows a label containing `Push Day` and `1 exercise`.
- **Open detail.** Run `"$AD" press id=WorkoutHistoryButton-0` and `"$AD" wait id=WorkoutHistoryHeading 5000`. The `WorkoutHistoryHeading` label contains `Push Day`, and `get attrs id=WorkoutHistorySetSummary-0-0` shows `Set 1, 185 pounds, 5 reps, RPE 8`.
- **Edit a set.** Run `"$AD" press id=EditWorkoutButton` and `"$AD" wait id=HistorySetWeightField-0-0 5000`. Then run `"$AD" fill id=HistorySetWeightField-0-0 "195"` and `"$AD" press id=SaveCompletedWorkoutEditButton`. The detail's `WorkoutHistorySetSummary-0-0` reads `Set 1, 195 pounds, 5 reps, RPE 8`.
- **Exercise mode.** Go back to the list with the back button (the `@eN` ref labeled `History` at the top, not the tab). In the `HistoryModePicker` segmented control, press its `Exercises` segment through its ref. Each row leads with an icon of its equipment, such as a barbell for `Bench Press`, or three dots when the equipment is Other or unknown. The icons are hidden from the accessibility tree, so check them in a screenshot; `--launch-args=--uitest-seed-history-showcase` seeds barbell, dumbbell, cable, and machine rows. Then run `"$AD" press id=ExerciseHistoryButton-0` and `"$AD" wait id=ExerciseHistoryHeading 5000`. Set rows use IDs that start with `ExerciseHistorySetValue-`, with labels that contain the set summary.
- **Record jump.** Launch with `--uitest-seed-strength-records`, `--uitest-strength-records-scenario`, and `long-history`, each as its own `--launch-args`, for 150 Bench Press workouts, and open the exercise as above. Run `"$AD" press id=ExerciseRecord-heaviestRep`. The list scrolls to a 315-pound set in the last workout and highlights it for about 2 seconds. The row must come to rest clear of the tab bar, and must not move when the highlight fades. `ExerciseRecord-estimated1RM` jumps to the middle instead.
- **Proof.** Capture the list, the detail before and after the edit, and the exercise history. The edit counts only if the reopened detail shows the new value.

## Gotchas

- An exercise's workout rows exist only near the visible part of the screen. Scroll to a row before you look for it, and don't count rows from one snapshot.
- On a detail screen the back button is labeled `History`, the same as the tab. Press the tab scoped to the tab bar (`-s "Tab Bar"`), and use the top-left ref to go back.
- `--uitest-seed-completed-bench-workout` takes the title as the next argument. Pass it as a second `--launch-args`, or the title flag eats the next flag.
- An edited set is saved only after `SaveCompletedWorkoutEditButton`. Backing out of the editor discards the change.
- Exercise history and the exercise picker read an on-disk store directly (`ExerciseHistoryStoreReader`), but walk the models for the baseline's in-memory store. Driving the baseline doesn't prove the direct read; `ExerciseHistoryStoreReaderTests` does.
- Seeded fixtures carry fixed past dates, such as `Nov 14, 2023` for some seeds. Assert titles and set labels, not dates.
