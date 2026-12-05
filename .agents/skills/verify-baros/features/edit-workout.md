# Edit a workout and its supersets

A user regroups and rearranges exercises in the active workout, and changes which exercises a completed workout holds. In the active workout, the exercise menu links an exercise into a superset or takes it out. The Edit Workout sheet changes the order, links or unlinks at the joints between rows, removes an exercise with a swipe that Undo reverses, and adds exercises, all as a draft that Save keeps and Cancel discards. A completed workout's editor adds, swaps, and removes exercises, and History shows the result once it's saved.

## Sub-features

- `edit-menu-link` links a single exercise to the next one from its exercise menu (`Superset with Next`), or to the one above (`Join Previous Superset`).
- `edit-menu-unlink` takes a member out of its superset from the exercise menu.
- `edit-sheet-joint` links or unlinks two neighbors at the joint button between their rows in Edit Workout.
- `edit-sheet-undo` steps the Edit Workout draft back one edit at a time.
- `edit-sheet-remove` removes an exercise with a swipe on its row in Edit Workout, and Undo puts it back where it was, still in its superset.
- `edit-sheet-reorder` moves a row, or a whole superset by its label's grip, to a new position.
- `edit-sheet-add` adds exercises from Edit Workout's Add Exercises, including Add as Superset.
- `edit-sheet-save-cancel` saves the draft to the workout, or discards it after Cancel asks first.
- `edit-completed-add` adds an exercise to a completed workout and logs a set on it.
- `edit-completed-swap` swaps a completed workout's exercise for another one. The swap warns when it drops logged sets.
- `edit-completed-remove` removes an exercise from a completed workout after a confirmation.

## How to get to it (user POV)

- Active workout → an exercise card's `•••` menu (`ExerciseMenuButton-N`).
- Active workout → `Edit` at the bottom left (`ActiveWorkoutEditButton`) opens the Edit Workout sheet.
- History → a workout → `Edit` (`EditWorkoutButton`) opens the completed workout's editor. Each exercise card has a `•••` menu (`HistoryExerciseMenuButton-N`), and `Add Exercise` (`AddHistoryExerciseButton`) is below the last card.
- The completed editor's `ReorderHistoryExercisesButton` opens the same reorder list, which closes with `DoneReorderExercisesButton` instead of Save. This run didn't drive that entry point.
- Templates have their own superset editor. See [templates.md](./templates.md).

## Driving it with agent-device

Preconditions:

- Active-workout steps: a baseline launch plus `--launch-args=--uitest-seed-long-name-active-workout --launch-args=--uitest-seed-supersets`. The app opens straight onto an active workout titled `Upper`, so wait with `"$AD" wait id=WorkoutTitle 15000` rather than for Home. It has six exercises: `Slingshot Pause Bench Press` (single, 2 of 3 sets done), a pair of `Pull-Up` and `Incline Dumbbell Press`, and a trio of `Chest Supported Row`, `Cable Overhead Triceps Extension`, and `Single-Arm Cable Lateral Raise`.
- Completed-workout steps: a fresh baseline launch plus `--launch-args=--uitest-seed-completed-bench-workout --launch-args="Push Day"`. This seeds one completed Bench Press workout with set 1 at 185 lb × 5 and RPE 8.
- `--uitest-seed-edit-workout` gives a four-exercise active workout titled `Edit Workout` with no supersets. The UI tests' add-and-reorder walkthrough uses it. Use the seeds above for this recipe.

Exercise menu:

- **Link from the menu.** Run `"$AD" press id=ExerciseMenuButton-0`. For a single exercise, the menu offers `SupersetWithNextButton-0` and, when there is an exercise above it, `JoinPreviousSupersetButton-N`. It never offers `RemoveFromSupersetButton-0`. Run `"$AD" press id=SupersetWithNextButton-0`. `"$AD" get attrs id=SupersetLabel` now reads `Superset of 3 exercises`, because the bench press joins the Pull-Up pair.
- **Unlink from the menu.** Run `"$AD" press id=ExerciseMenuButton-0`. The menu for a member offers `RemoveFromSupersetButton-0` and no link actions. Run `"$AD" press id=RemoveFromSupersetButton-0`. `SupersetLabel` reads `Superset of 2 exercises` again.

Edit Workout sheet (start from a fresh launch with the superset seeds):

- **Open.** Run `"$AD" press id=ActiveWorkoutEditButton` and `"$AD" wait id=ReorderExercisesList 5000`. The sheet is titled `Edit Workout`. Save (`SaveReorderExercisesButton`) and Undo (`ReorderUndoButton`) stay disabled until you change something. Each row is a cell labeled with the exercise name, and each superset's label row reads `Superset of N exercises`. Each joint `SupersetLinkButton-N` sits between rows N and N+1. Its label reads `Link A and B` or `Unlink A and B`: `SupersetLinkButton-0` is `Link Slingshot Pause Bench Press and Pull-Up`, and `SupersetLinkButton-1` is `Unlink Pull-Up and Incline Dumbbell Press`.
- **Link at a joint, then Undo.** Run `"$AD" press id=SupersetLinkButton-0`. Its label becomes `Unlink Slingshot Pause Bench Press and Pull-Up`, the first label row reads `Superset of 3 exercises`, and Save and Undo enable. Then run `"$AD" press id=ReorderUndoButton`. The joint reads `Link ...` again, the label row is back to `Superset of 2 exercises`, and Save is disabled again.
- **Swipe to remove, then Undo.** Run `"$AD" snapshot -i --json` and read the `rect` of the cell labeled `Incline Dumbbell Press`. Swipe from 60% to 25% of its width at its vertical center. On iPhone 17 that is `"$AD" swipe 238 378 108 378`. Then run `"$AD" wait 'label="Remove Incline Dumbbell Press"' 3000` and `"$AD" press 'label="Remove Incline Dumbbell Press"'`. The row is gone, `"$AD" get attrs id=ReorderNotice` reads `Removed Incline Dumbbell Press`, and Pull-Up's joint now reads `Link Pull-Up and Chest Supported Row`. Run `"$AD" press id=ReorderUndoButton`. The row returns, the joint above it reads `Unlink Pull-Up and Incline Dumbbell Press`, and Save is disabled again.
- **Move a superset by its grip.** Run `"$AD" snapshot -i`. Each row and label row has an image labeled `Drag` at its right edge, which is the grip. Drag the trio's grip onto the row above the pair, holding at each end: `"$AD" gesture drag <trio label's Drag ref> <Slingshot Pause Bench Press cell ref> 800 1500 800`. The cells now read, in order: Slingshot Pause Bench Press, `Superset of 3 exercises`, Chest Supported Row, Cable Overhead Triceps Extension, Single-Arm Cable Lateral Raise, `Superset of 2 exercises`, Pull-Up, Incline Dumbbell Press. The trio moved as one block, and Save enables.
- **Add as a superset.** Run `"$AD" press id=EditWorkoutAddExercisesButton`. Then run `"$AD" press 'id="ExercisePickerRow-Back Squat-Barbell"'`. Only `ExercisePickerAddSelectedButton` appears. Run `"$AD" press 'id="ExercisePickerRow-Biceps Curl-Dumbbell"'`. `ExercisePickerAddAsSupersetButton` appears, and the add button reads `Add 2 Exercises`. Run `"$AD" press id=ExercisePickerAddAsSupersetButton` and `"$AD" wait id=ReorderExercisesList 5000`. Back Squat and Biceps Curl are at the end under a new `Superset of 2 exercises` label row.
- **Save.** Run `"$AD" press id=SaveReorderExercisesButton` and `"$AD" wait absent id=ReorderExercisesList 5000`. On the active workout, `get attrs id=ExerciseHeader-N` reads, from 0 to 7: Slingshot Pause Bench Press, Chest Supported Row, Cable Overhead Triceps Extension, Single-Arm Cable Lateral Raise, Pull-Up, Incline Dumbbell Press, Back Squat (`0/1`), and Biceps Curl (`0/1`). Cards below the screen aren't in the tree, so pan between reads with `"$AD" gesture pan 200 600 0 -400 600`.
- **Cancel discards.** Reopen the sheet, press `id=SupersetLinkButton-0`, then `id=CancelReorderExercisesButton`. A `Discard your changes?` prompt appears. Run `"$AD" press 'label="Discard Changes"'`. Reopen the sheet: `SupersetLinkButton-0` reads `Link ...` again. With no changes, Cancel closes the sheet without asking.

Completed workout (fresh launch with the completed seed):

- **Open the editor.** Run `"$AD" press 'role=button label=History' -s "Tab Bar"`, then run `"$AD" press id=WorkoutHistoryButton-0` and `"$AD" wait id=WorkoutHistoryHeading 5000`. The detail shows `Set 1, 185 pounds, 5 reps, RPE 8`. Run `"$AD" press id=EditWorkoutButton` and `"$AD" wait id=SaveCompletedWorkoutEditButton 5000`.
- **Add an exercise.** Run `"$AD" press id=AddHistoryExerciseButton`. In the picker, `get attrs 'id="ExercisePickerRow-Bench Press-Barbell"'` reads `Bench Press, Barbell • Chest, Already added` with `"enabled": false`. Run `"$AD" press 'id="ExercisePickerRow-Back Squat-Barbell"'` and `"$AD" press id=ExercisePickerAddSelectedButton`. A Back Squat card appears. Its set row is below the screen, so run `"$AD" scroll down --until id=HistorySetCompletionButton-1-0`. Then run `"$AD" fill id=HistorySetWeightField-1-0 "225"`, `"$AD" fill id=HistorySetRepsField-1-0 "5"`, and `"$AD" press id=DismissKeyboardButton`. Finally run `"$AD" press id=HistorySetCompletionButton-1-0`, whose label becomes `Mark set incomplete`.
- **Swap an exercise.** Run `"$AD" press id=HistoryExerciseMenuButton-0`. The menu has `SwapHistoryExerciseButton-0`, `HistorySupersetWithNextButton-0`, and `RemoveHistoryExerciseButton-0`. Run `"$AD" press id=SwapHistoryExerciseButton-0`. The `Swap Exercise` picker shows Bench Press as `Current exercise`, disabled. Run `"$AD" fill 'label="Search exercises"' "Overhead Press"`, then `"$AD" press 'id="ExercisePickerRow-Overhead Press-Barbell"'`. `get attrs id=ExercisePickerConfirmSwapButton` shows the label `Swap for Overhead Press` and the value `Removes 1 logged set from Bench Press`. Press it, then `wait absent` for it, and press again if it's still there. `HistoryExerciseMenuButton-0` now reads `Overhead Press options`, and its weight field is empty (`LBS`).
- **Save and check History.** Run `"$AD" press id=SaveCompletedWorkoutEditButton` and `"$AD" wait id=WorkoutHistoryHeading 5000`. The `WorkoutHistorySummary` label reads `1:00:00, 2 exercises, 1 set`. The detail shows `Overhead Press` with `0 sets`, and `Back Squat` with `Set 1, 225 pounds, 5 reps`.
- **Remove an exercise.** Run `"$AD" press id=EditWorkoutButton`, `"$AD" scroll down --until id=HistoryExerciseMenuButton-1`, `"$AD" press id=HistoryExerciseMenuButton-1`, and `"$AD" press id=RemoveHistoryExerciseButton-1`. A `Remove Back Squat?` dialog says `This removes the exercise and its sets from this workout when you save.` Run `"$AD" press id=ConfirmRemoveHistoryExerciseButton`, then `"$AD" wait absent id=HistoryExerciseMenuButton-1 3000`. Then run `"$AD" press id=SaveCompletedWorkoutEditButton`. `WorkoutHistorySummary` reads `1:00:00, 1 exercise, 0 sets`, and Back Squat is gone.
- **Proof.** Capture `screenshot` and `snapshot -i` at the seeded workout, each menu, the sheet at rest, the linked joint, the revealed Remove, the dragged order, the saved active workout, the Discard prompt, the completed editor, the swap confirmation, and each History detail. Write the `ExerciseHeader-N` order and the History summary and set labels into `README.txt`.

## Gotchas

- `swipe` and `scroll` don't move the active workout sheet. They report success, and the tree stays the same. Use `"$AD" gesture pan 200 600 0 -400 600` to scroll it down, or `0 400` to scroll up. Cards that are off screen aren't in the accessibility tree at all. `scroll down --until` does work in the Edit Workout list and the completed editor.
- `snapshot -i` prints labels, not identifiers. Use `get attrs` to read one element's ID, label, value, and rect, or `snapshot -i --json` for many. Row identifiers are `ReorderExerciseRow-<uuid>`, which is stable for the seeded workout, but the cell's label (the exercise name) is easier to match.
- `find <text>` taps its match unless you name another action, so it's not a read-only check. Use `get attrs` or `is exists`.
- A `gesture drag` that drops onto the destination's grip moves nothing. The block's center has to pass above the destination row's top, as the UI test helper `dragSuperset` computes. Dropping onto the cell above the destination works, and so do a hold and a slow move (`800 1500 800`). Check the new order in `snapshot -i` after every drag.
- `JoinPreviousSupersetButton-0` never exists, because the first exercise has nothing above it. A member's menu has no link actions, only `RemoveFromSupersetButton-N`.
- On iOS 27, Cancel's prompt is a popover with only `Discard Changes`. A tap outside it, on the element labeled `dismiss popup`, keeps editing. On iOS 26 the prompt also lists `Keep Editing`.
- `ExercisePickerSwapImpactText` matches two elements, the warning icon and the text, so `get attrs` on it fails as ambiguous. The confirm button's `value` carries the same message.
- The swap confirm button ignores taps for 0.7 s after it appears, so the first press can do nothing. Press it, `wait absent`, and retry.
- After the completed seed launch, `id=HistoryTab` didn't match even on iOS 27.2, so it can fail on either OS. Press tabs scoped to the tab bar, as [README.md](./README.md) says.
- A swap drops the original exercise's logged sets. The replacement starts with one empty set, which isn't saved, so History shows it with `0 sets`.
- `ConfirmRemoveHistoryExerciseButton` appears twice in the tree, because the dialog nests a copy. `press id=...` acted on the right one in this run. If it reports an ambiguous match, press the first `Remove Exercise` ref.
