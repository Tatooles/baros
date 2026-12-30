# Templates

A template is a saved, named list of exercises. Users create templates, start workouts from them, save a finished workout as a template, and delete templates after a confirmation.

## Sub-features

- `template-create` creates a named template with exercises.
- `template-start` starts an active workout from a template, keeping its title and exercise order.
- `template-from-finish` saves a finished workout as a new template from the Finish sheet.
- `template-delete` deletes a template after a confirmation alert, and Cancel keeps it.

## How to get to it (user POV)

- Home → `Start Workout` → `Templates`.
- Settings → `Templates` (`SettingsTemplatesLink`).
- Finish sheet → `Save as Template` toggle.

## Driving it with agent-device

Preconditions:

- A fresh baseline launch with no extra seed arguments, and no templates.

- **Open templates.** Run `"$AD" press id=StartWorkoutButton`, then `"$AD" press id=UseTemplateButton`, then `"$AD" wait id=EmptyNewTemplateButton 5000`. The empty state offers a new template.
- **Create.** Run `"$AD" press id=EmptyNewTemplateButton` and `"$AD" wait id=TemplateNameField 5000`. Type the name with `"$AD" type "Legs"`, since the field takes focus. The list reads `No exercises` (`ReorderExercisesEmptyState`), and `SaveTemplateButton` stays dimmed and disabled until an exercise is added. Run `"$AD" press id=EditWorkoutAddExercisesButton`, `"$AD" press 'id="ExercisePickerRow-Bench Press-Barbell"'`, `"$AD" press 'id="ExercisePickerRow-Back Squat-Barbell"'`, and `"$AD" press id=ExercisePickerAddSelectedButton`. Then run `"$AD" press id=SaveTemplateButton` and `"$AD" wait id=TemplateRow-Legs 5000`.
- **Cancel asks first.** In a new or edited template, after a name is typed or an exercise added, `"$AD" press id=CancelReorderExercisesButton` shows `Discard your changes?`. `"$AD" press 'label="Discard Changes"'` closes the editor without a template.
- **Start from it.** Run `"$AD" press id=TemplateRow-Legs` and `"$AD" wait id=TemplateReviewTitle 5000`, whose label is `Legs`. Then run `"$AD" press id=StartFromTemplateButton` and `"$AD" wait id=WorkoutTitle 5000`. `get attrs id=WorkoutTitle` shows the value `Legs`, and the cards list Bench Press, then Back Squat.
- **Save from finish.** Relaunch from the baseline first, because the previous step left a `Legs` workout active. Start a blank workout with Bench Press as in [log-workout.md](./log-workout.md). Run `"$AD" press id=FinishWorkoutButton`. Set the title with `"$AD" fill id=FinishWorkoutTitleField "Push Day"`, then press the keyboard toolbar's `Done` button, `"$AD" press id=DismissKeyboardButton`. Then press the switch `id=SaveAsTemplateToggle` and `id=SaveWorkoutButton`. Reopen Start Workout → Templates, and `TemplateRow-Push Day` exists.
- **Delete.** This step assumes `Legs` is the only template. After the Save-from-finish step, relaunch and recreate `Legs` first. Settings → `id=SettingsTemplatesLink`, then long-press the row with `"$AD" longpress id=TemplateRow-Legs`. Press `Delete`. An alert titled `Delete “Legs”?` appears. Press `Cancel` and the row remains. Repeat and confirm `Delete`, and `EmptyNewTemplateButton` returns.
- **Proof.** Capture the template list, the review screen, and the active workout started from the template, with its title and exercise order.

## Gotchas

- Template row IDs embed the name, such as `TemplateRow-Push Day`. Quote IDs with spaces.
- The Save as Template toggle appears only for a workout that didn't start from a template. A template workout instead shows `FinishTemplatePicker` once its exercises differ.
- `--uitest-fail-template-save` makes the template save fail while the workout still saves. Use it only when verifying that failure path.
