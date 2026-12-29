# Log a workout

A user starts a workout from Home, adds exercises, logs each set's weight, reps, and RPE, then finishes and saves it. The saved workout appears on Home's ring and in History with the exact sets entered.

## Sub-features

- `log-start-blank` starts an empty workout from Home → Start Workout → Blank Workout.
- `log-add-exercise` adds an exercise from the Add Exercises picker.
- `log-set-entry` records weight, reps, and RPE for a set, which marks the set complete and starts the rest timer.
- `log-set-suggestions` shows in gray, in each empty field, the value ✓ would record. That is last time's number for the set, or a copy of the set above where last time repeated it or had no such set. A field showing another number has `last 185` under it.
- `log-close-near-miss` never changes a set when a tap lands just beside the RPE and Close Keyboard buttons above the keyboard.
- `log-rest-controls` adjusts rest, skips it and restores the original deadline while Undo is available.
- `log-set-save-recovery` keeps Retry and Discard Edit available if saving the same edit fails again.
- `log-superset-round` completes superset sets one at a time. A ✓ or an RPE completes only that set. Rest starts once every member has finished that round.
- `log-finish-save` finishes the workout from the Finish sheet and returns to Home.
- `log-keep-going` cancels the Finish sheet with Keep Going, which leaves the workout active.
- `log-minimize` minimizes the active workout to the accessory above the tab bar and reopens it.
- `log-keep-collapsed` keeps collapsed exercises collapsed after a minimize, Full History, or a relaunch. A finished exercise the user reopened stays open.

## How to get to it (user POV)

- Home → `Start Workout` → `Blank Workout`.
- Home → `Start Workout` → `Use Past Workout` (needs a completed workout) or `Templates` (see [templates.md](./templates.md)).
- The `ActiveWorkoutAccessory` above the tab bar reopens a minimized workout from any tab.
- Tap weight, reps or time to highlight that set. Check the set or give it an RPE to start rest. If the row scrolls away or the exercise is collapsed, tap the timer in the header.

## Driving it with agent-device

Preconditions:

- A fresh baseline launch, as described in [README.md](./README.md), with no extra seed arguments.
- Home shows `No workouts yet.`

- **Start blank.** Run `"$AD" press id=StartWorkoutButton`. The Start Workout sheet lists `Blank Workout`, `Use Past Workout` (disabled, "None yet"), and `Templates`. Then run `"$AD" press id=StartBlankWorkoutButton` and `"$AD" wait id=WorkoutTitle 5000`. The active workout opens titled `Workout`, with today's date and a running clock.
- **Add Bench Press.** Run `"$AD" press id=AddExerciseButton`, then `"$AD" press 'id="ExercisePickerRow-Bench Press-Barbell"'`, then `"$AD" press id=ExercisePickerAddSelectedButton`. Finally run `"$AD" wait id=SetWeightField-0-0 8000`. A Bench Press card (Barbell • Chest) appears with set 1 empty.
- **Enter the set.** Run `"$AD" fill id=SetWeightField-0-0 "185"` and `"$AD" fill id=SetRepsField-0-0 "5"`. Check that `SetNumber-0-0` is selected and the row has a blue outline. Then run `"$AD" press id=RPEToolbarButton`, then `"$AD" wait id=RPEChip-8 2000 || { "$AD" press id=RPEToolbarButton; "$AD" wait id=RPEChip-8 5000; }`, then `"$AD" press id=RPEChip-8`. `"$AD" get attrs id=SetWeightField-0-0` shows `"value": "185"`. The set row shows `185`, `5`, and `@8` with a check, and a rest-timer bar starts under it.
- **Set suggestions (`log-set-suggestions`).** In a separate run, add `--launch-args=--uitest-seed-completed-bench-workout --launch-args="Past Push"` to the baseline. Start blank, add Bench Press and press `id=AddSetButton-0`. `get attrs` on `id=SetWeightField-0-0` and `id=SetRepsField-0-0` reads `Suggested 185` and `Suggested 5`. Set 2 reads the same, though last time had one set. Press `id=SetWeightField-0-0` and run `"$AD" type "195"`. Set 1 gets `id=SetWeightLast-0-0`, labeled `Last time 185`, and set 2 reads `Suggested 195` with no `SetWeightLast-0-1`. Press `id=SetCompletionButton-0-0`. Set 1 reads `195` and `5`.
- **Close Keyboard near misses (`log-close-near-miss`).** In a separate run, add `--launch-args=--uitest-seed-large-active-workout` to the baseline. Press `id=SetRepsField-0-1` and read the rects of `id=RPEToolbarButton` and `id=DismissKeyboardButton`. Press a point 6 pt above Close Keyboard, then, with set 2 selected again, one 3 pt left of it, in the gap. Each closes the keyboard and every set still reads `Mark set complete`. Select set 2 again and press 6 pt above RPE. The numbers open. With RPE off, repeat the first press.
- **Rest controls (`log-rest-controls`).** After logging the set, press `id=AddSetButton-0` and `id=SetWeightField-0-1`. The blue highlight follows set 2. Check that `RestTimerValue`, `−15`, `+15` and `Skip` stay between the two rows while typing. Run `"$AD" press 'label="Add 15 seconds"'` and `"$AD" press 'label="Subtract 15 seconds"'`. Read `get attrs id=RestTimerValue` after each change. Press `id=SkipRestButton` and then `id=UndoSkipRestButton` within four seconds. VoiceOver gives up to ten seconds. Both windows close when the original rest would have ended. The countdown resumes with the remaining time. Set 1 stays checked and set 2 keeps focus.
- **Header and expiry.** Dismiss the keyboard and press `id=ExerciseHeader-0` to fold the exercise. Tap `id=RestTimerHeaderBadge`, then `id=SkipRestButton`. With VoiceOver off, wait for Undo to appear and then disappear with `"$AD" wait id=UndoSkipRestButton 2000` and `"$AD" wait absent id=UndoSkipRestButton 6000`. Reopen the exercise. The set stays checked and rest stays off. In a separate run, pressing a checked set again during rest cancels its timer and keeps its weight and reps.
- **Larger text.** Launch with `--launch-args=--uitest-seed-large-active-workout --launch-args=-UIPreferredContentSizeCategoryName --launch-args=UICTContentSizeCategoryAccessibilityL`. Confirm `SetAccessibilityBottomRow-0-0` exists. Complete the first set and scroll the timer into view. The countdown sits above the adjustment buttons and Skip. The header count stays on one line as the timer moves into and out of the header.
- **Repeated save failure (`log-set-save-recovery`).** In a separate in-memory run, add `--launch-args=--uitest-fail-active-set-save-always` to the baseline. Start blank and add Bench Press. Press `id=SetWeightField-0-0`, type `120` and press `id=FinishWorkoutButton` while the field has focus. At “Couldn't save this edit”, go Home and reopen Baros without `--relaunch`. Press `'label="Retry"'` twice, checking after each attempt that both choices return. Press `'label="Discard Edit"'`. The weight is empty, the workout remains open and pressing Finish again opens the Finish sheet.
- **Superset round (`log-superset-round`).** Relaunch with `--launch-args=--uitest-seed-long-name-active-workout --launch-args=--uitest-seed-supersets --launch-args=--uitest-rest-30-seconds` added to the baseline. Exercises 1 and 2 (Pull-Up, Incline Dumbbell Press) form a superset. Press `id=ExerciseHeader-0` to collapse the first card, then `id=SetRepsField-1-0`, `id=RPEToolbarButton`, and `id=RPEChip-8`. `get attrs id=SetCompletionButton-2-0` still reads `Mark set complete`, and `is exists 'label="Rest timer"'` fails. Run `"$AD" scroll down 0.5` so the partner clears the bottom buttons. Press `id=SetCompletionButton-2-0` and wait for `id=RestTimerValue`. One rest row appears under the set that completed the round. Uncheck either member and verify the timer disappears.
- **Keep exercises collapsed (`log-keep-collapsed`).** Relaunch with `--launch-args=--uitest-seed-edit-workout` added to the baseline. Press `id=SetCompletionButton-0-2` to finish Bench Press, pan the list up with `"$AD" gesture pan 201 600 0 -130 600`, and press `id=SetCompletionButton-1-0`. Bench Press collapses by itself. Press `id=ExerciseHeader-1` to collapse Pull-Up. Minimize with `"$AD" gesture pan 201 72 0 700 400`, then press `id=ActiveWorkoutAccessory`. `wait absent id=SetWeightField-0-0 1000` and `wait absent id=SetWeightField-1-0 1000` both pass. The in-memory store can't cover a relaunch; `testDiskBackedActiveSetDraftAndCollapsedExerciseSurviveAppRelaunch` does.
- **Finish.** Run `"$AD" press id=FinishWorkoutButton` and `"$AD" wait id=SaveWorkoutButton 8000`. The Finish sheet shows the save action. For `log-keep-going`, press `id=KeepGoingButton` instead and `wait id=WorkoutTitle`.
- **Save.** Run `"$AD" press id=SaveWorkoutButton`, then `"$AD" wait id=HomeTitle 8000` and `"$AD" wait absent id=ActiveWorkoutAccessory 5000`. Home now reads `1 workout in the past 30 days.` with a `Today` entry.
- **Confirm in History.** Run `"$AD" press 'role=button label=History' -s "Tab Bar"` and `"$AD" wait id=WorkoutHistoryButton-0 8000`. `get attrs` on that ID shows a label like `Dec 5, 2026, Workout, 01:10, 1 exercise, 1 set`. Then run `"$AD" press id=WorkoutHistoryButton-0` and `"$AD" wait id=WorkoutHistorySetSummary-0-0 8000`. `get attrs` shows the label `Set 1, 185 pounds, 5 reps, RPE 8`.
- **Proof.** Capture `screenshot` and `snapshot -i` at the empty Home, the filled set, the Finish sheet, Home after saving, the History list, and the History detail. Put them in `$EVIDENCE` as `01-home-empty` through `06-history-detail`, and write the History labels into `README.txt`.

## Gotchas

- **Watch rest.** With a paired Watch recording, complete a set or superset round on the iPhone. Compare the Watch dial to the phone after ±15, a replacement set and a reconnect. Skip, undo, disable rest and let it expire in separate runs. Each must restore the regular elapsed time and BPM layout without the stopwatch. Check VoiceOver for remaining rest, elapsed time, heart rate and End. For layout evidence alone, launch the Debug Watch app with `--uitest-watch-recording --uitest-watch-rest` (12 seconds left) or just `--uitest-watch-recording` (no rest).
- For a cold Watch start, use a paired iPhone and Watch with Health writing enabled. Start blank immediately after opening Baros and confirm you can add an exercise while the Watch connects. Check [Watch launches](./settings.md) for one request and claim. Keep the workout open for 15 seconds after the claim. The Watch timer should keep counting until you discard the test workout, with no failed reply. A phone-only simulator can verify workout entry, but can't prove a Watch handoff. The activation and timeout cases run deterministically in `AppleHealthWatchWriterTests` and `WatchLaunchHandshakeTests`.
- `--settle` never settles on the active workout screen, because the elapsed clock and rest timer keep changing. Press, then `wait` for the next ID.
- A press on `id=RPEToolbarButton` right after `fill` can land while the keyboard toolbar is still sliding up, and the chips never appear. Wait for `id=RPEChip-8` and press once more if it is missing, as the Enter the set step does.
- Choosing an RPE chip dismisses the keyboard, so `id=DismissKeyboardButton` no longer exists. Pressing it then fails with `Selector did not match`.
- The exercise row ID contains spaces. Quote the whole selector: `'id="ExercisePickerRow-Bench Press-Barbell"'`.
- `log-minimize` has no button. Drag the `Sheet Grabber` to near the bottom of the screen: `"$AD" gesture pan 201 72 0 700 400` on a 402-point-wide iPhone. Pulling the list down when it is already at the top minimizes the workout too.
- Seeding with `--uitest-seed-completed-bench-workout` doesn't prove `log-finish-save`. It writes the result directly. Use it only as a precondition for other features.
- The History label includes the elapsed duration, so it changes on every run. Assert the set summary label exactly, and the list label only by its `1 exercise, 1 set` suffix.
