# Exercise picker and library

A user picks exercises from a searchable list whenever they add to a workout, swap one exercise for another, or browse the exercise library in Settings. The picker selects several exercises at once and can add them as a superset. It sorts by recent, most performed, or name, and has its search field at the bottom. A search with no match offers to create that exercise, and the new exercise comes back already selected. The Exercise Library in Settings searches across name, equipment, and muscle, and it creates exercises the same way.

## Sub-features

- `picker-multi-select` toggles several exercises and keeps the count on the add button (`Add 2 Exercises`), in the order the user picked them.
- `picker-already-added` shows exercises already in the workout as `Already added`, disabled.
- `picker-sort` changes the order with the sort menu (Recent, Most performed, Name) and keeps the picks.
- `picker-search` filters from the search field at the bottom without losing the picks. The add buttons stay above the keyboard.
- `picker-add-superset` adds two or more picks as one superset with `Add as Superset`.
- `picker-create-from-search` creates an exercise from a search with no match. The editor opens with the typed name, and the new exercise returns selected with the search cleared.
- `picker-swap` replaces one exercise with another, marks the current one, and says what the swap drops before you confirm.
- `picker-cancel` closes the picker without adding anything.
- `library-search` filters the Settings exercise library across name, equipment, and muscle.
- `library-create-from-search` creates an exercise from a library search with no match. The Archived segment offers no create action.

## How to get to it (user POV)

- Active workout → `Add Exercise` (`AddExerciseButton`) opens `Add Exercises`.
- Active workout → `Edit` → `Add Exercises` (`EditWorkoutAddExercisesButton`). See [edit-workout.md](./edit-workout.md).
- Active workout → an exercise's `•••` menu → `Swap Exercise` (`SwapExerciseButton-N`) opens `Swap Exercise`.
- History → a workout → `Edit` → `Add Exercise` (`AddHistoryExerciseButton`), or an exercise's menu → `Swap Exercise` (`SwapHistoryExerciseButton-N`). See [edit-workout.md](./edit-workout.md).
- History → a workout → `Edit` → `ReorderHistoryExercisesButton`, which shows only with two or more exercises → `Add Exercises` (`EditWorkoutAddExercisesButton`). Not yet driven with agent-device.
- The template editor's add-exercise flow uses the same picker. See [templates.md](./templates.md). This recipe doesn't drive it.
- Settings → `Exercise Library` (`SettingsExerciseLibraryLink`) opens the library, titled `Exercises`. This is a separate list, not the picker.

## Driving it with agent-device

Preconditions:

- A fresh baseline launch with no seed arguments. The baseline's `--uitest-reset-exercise-picker-sort` starts the sort at `Recent`.
- For the picker steps, start a blank workout: run `"$AD" press id=StartWorkoutButton`, `"$AD" press id=StartBlankWorkoutButton`, and `"$AD" wait id=WorkoutTitle 5000`.

Picker:

- **Open.** Run `"$AD" press id=AddExerciseButton` and `"$AD" wait 'id="ExercisePickerRow-Bench Press-Barbell"' 5000`. The picker is titled `Add Exercises`. `get attrs id=ExercisePickerSortMenu` reads `Sort: Recent`. No add button shows until something is picked: `"$AD" wait absent id=ExercisePickerAddSelectedButton 1000` passes. The search field, labeled `Search exercises`, is at the bottom of the screen.
- **Multi-select.** Press `'id="ExercisePickerRow-Bench Press-Barbell"'`, then `'id="ExercisePickerRow-Back Squat-Barbell"'`, then Bench Press twice more, to deselect it and pick it again. In `snapshot -i`, both rows show `[selected]`. `ExercisePickerAddSelectedButton` reads `Add 2 Exercises`, and `ExercisePickerAddAsSupersetButton` (`Add as Superset`) appears beside it.
- **Sort.** Run `"$AD" press id=ExercisePickerSortMenu`, then `"$AD" press 'label="Most performed"'`. The menu also offers `Recent` and `Name`. The menu now reads `Sort: Most performed`, and the add button still reads `Add 2 Exercises`.
- **Search.** Run `"$AD" fill 'label="Search exercises"' "Overhead Press"`, then `"$AD" press 'id="ExercisePickerRow-Overhead Press-Barbell"'`. The add button reads `Add 3 Exercises` and is hittable, and both actions sit above the keyboard.
- **Add as Superset.** Run `"$AD" press id=ExercisePickerAddAsSupersetButton` and `"$AD" wait id=ExerciseHeader-0 5000`. The keyboard is gone. `ExerciseHeader-0` through `-2` read Back Squat, Bench Press, and Overhead Press, which is the order picked, and `SupersetLabel` reads `Superset of 3 exercises`. If `ExerciseHeader-2` isn't in the tree, pan down with `"$AD" gesture pan 200 600 0 -400 600` first.
- **Already added.** Run `"$AD" press id=AddExerciseButton`. It stays pinned at the bottom, so no pan is needed. `get attrs 'id="ExercisePickerRow-Bench Press-Barbell"'` reads `Bench Press, Barbell • Chest, Already added` with `"enabled": false`.
- **Create from a search with no match.** Run `"$AD" fill 'label="Search exercises"' "Zercher Carry"`. A `No Matching Exercises` section shows one row, `ExercisePickerCreateExerciseFromSearchButton`, labeled `Create new exercise “Zercher Carry”`. Press it, then run `"$AD" wait id=ExerciseNameField 3000`. The `Create Exercise` editor opens with no keyboard. Its name field has the value `Zercher Carry`, and `ExerciseEquipmentPicker` reads `Equipment, Barbell`. Run `"$AD" press id=ExerciseEditorSaveButton` and `"$AD" wait id=ExercisePickerAddSelectedButton 3000`. Back in the picker, the search field's value is the placeholder `Search exercises` again, and the add button reads `Add 1 Exercise`. Run `"$AD" press id=ExercisePickerAddSelectedButton` and `"$AD" wait id=ExerciseHeader-3 5000`. `ExerciseHeader-3` reads `Zercher Carry, Barbell • Chest, 0/1`.
- **Swap.** Run `"$AD" press id=ExerciseMenuButton-3` and `"$AD" press id=SwapExerciseButton-3`. The picker is titled `Swap Exercise`, and no confirm button shows yet. Run `"$AD" fill 'label="Search exercises"' "Barbell Row"`, then `"$AD" press 'id="ExercisePickerRow-Barbell Row-Barbell"'`. Run `"$AD" wait 'label="Swap for Barbell Row"' 3000`. That's the confirm button, `ExercisePickerConfirmSwapButton`, and `get attrs id=ExercisePickerSwapImpactText` reads `Zercher Carry has nothing logged yet`. Run `"$AD" press id=ExercisePickerConfirmSwapButton`, then `"$AD" wait absent id=ExercisePickerConfirmSwapButton 2000 || { "$AD" press id=ExercisePickerConfirmSwapButton; "$AD" wait absent id=ExercisePickerConfirmSwapButton 5000; }`. `ExerciseHeader-3` now reads `Barbell Row, Barbell • Upper Back, 0/1`, in the same position.
- **Cancel.** Run `"$AD" press id=AddExerciseButton`, `"$AD" fill 'label="Search exercises"' "Biceps Curl"`, and `"$AD" press 'id="ExercisePickerRow-Biceps Curl-Dumbbell"'`. The add button reads `Add 1 Exercise`. Run `"$AD" press 'label="Close"'` to end the search, then `"$AD" press id=ExercisePickerCancelButton` and `"$AD" wait absent id=ExercisePickerCancelButton 5000`. Reopen the picker with `"$AD" press id=AddExerciseButton`, then run `"$AD" fill 'label="Search exercises"' "Biceps Curl"` and `"$AD" wait 'id="ExercisePickerRow-Biceps Curl-Dumbbell"' 5000`. `"$AD" wait absent id=ExercisePickerAddSelectedButton 1000` passes, and `get attrs 'id="ExercisePickerRow-Biceps Curl-Dumbbell"'` doesn't read `Already added`, so nothing was added.

Exercise Library (fresh baseline launch):

- **Open.** Run `"$AD" press 'role=button label=Settings' -s "Tab Bar"`. Then run `"$AD" scroll down --until id=SettingsExerciseLibraryLink` and `"$AD" press id=SettingsExerciseLibraryLink`. The `Exercises` list shows an `Active`/`Archived` segmented control (`ExerciseLibraryFilter`), rows like `Back Squat, Barbell • Quads`, and a `CreateExerciseButton` in the navigation bar labeled `Add`.
- **Search across fields.** The search field is hidden until you pull the list down: `"$AD" gesture pan 200 300 0 200 500`. Then run `"$AD" find search fill "barbell bench chest" --first`. The only exercise row left is `Bench Press, Barbell • Chest` (`ExerciseLibraryRow-Bench Press-Barbell`).
- **Create from no match.** Run `"$AD" find search fill "Zercher Carry" --first`. A `No Matching Exercises` section shows `ExerciseLibraryCreateExerciseFromSearchButton`, labeled `Create new exercise “Zercher Carry”`. Press it. `ExerciseNameField` has the value `Zercher Carry`. Run `"$AD" press id=ExerciseEditorSaveButton`. `ExerciseLibraryRow-Zercher Carry-Barbell` appears, labeled `Zercher Carry, Barbell • Chest`. Press `'label="Archived"'`: the list shows `No Matching Exercises` with no create row. Press `'label="Active"'`, and the new row is back.
- **Check it in the picker.** Press `'label="Close"'` to end the search, then run `"$AD" press 'role=button label=Home' -s "Tab Bar"` and start a blank workout. Open `Add Exercise` and search `Zercher`. `ExercisePickerRow-Zercher Carry-Barbell` reads `Zercher Carry, Barbell • Chest, Never performed`.
- **Proof.** Capture `screenshot` and `snapshot -i` at the empty picker, the two picks, the search with the keyboard up, the added superset, the no-match row, the create editor, the created pick, the swap confirmation, the library list, the multi-field search, the library no-match row, the created library row, and the picker showing it. Write the header order and the button labels into `README.txt`.

## Gotchas

- The picker's search field is labeled `Search exercises`, so `fill 'label="Search exercises"' "..."` works. The library's field is labeled only `Search`, and so is an icon inside it. With the keyboard up, the keyboard's `search` key matches too. Use `find search fill "..." --first`, which fills the search field.
- While a search field is active, search shows a `Close` button beside the field, the picker's Cancel can't be pressed, and the tab bar sits behind the keyboard. Taps on either fail with `Selector did not match` or `behind the visible keyboard`. Press `'label="Close"'` first.
- After you create an exercise under the `Most performed` or `Recent` sort, its row can be far down the list and out of the tree. Check the pick through the add button's count and the header that results, not by waiting for the row.
- For a moment after the swap confirm button appears, `id=ExercisePickerConfirmSwapButton` also matches a container and fails as `AMBIGUOUS_MATCH`. Wait for its label first.
- The swap confirm button ignores taps for 0.7 s after it appears. Press it, `wait absent`, and retry.
- Unlike the active workout sheet, the picker and the library scroll with `scroll`.
- The library leaves the typed search in place after you create an exercise. Close the search before you leave the screen, or the keyboard covers the tab bar.
