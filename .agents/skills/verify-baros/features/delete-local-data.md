# Delete local data

A signed-out user can erase every workout stored on the iPhone from Settings → Privacy & Data. They have to type `DELETE` to confirm. This is a data-safety flow: a failed reset must keep history intact and allow a retry.

## Sub-features

- `reset-confirm-gate` keeps Delete disabled until the field reads `DELETE`.
- `reset-success` erases local workouts and returns to Settings with the Settings tab selected.
- `reset-failure` shows `DeleteDataErrorMessage` when the reset fails, leaves History unchanged, and allows a retry.

## How to get to it (user POV)

- Tab bar → `Settings` → `Privacy & Data` → `Delete Local Data` (`SettingsDeleteLocalDataRow`), shown while signed out.

## Driving it with agent-device

Preconditions:

- A baseline launch, which includes `--uitest-in-memory-store`, plus `--launch-args=--uitest-seed-completed-bench-workout --launch-args="Reset Check"`, so there is history to erase. Never add `--uitest-reset-persistent-store`.
- For `reset-failure`, also add `--launch-args=--uitest-fail-local-reset-once`.

- **See the data first.** Run `"$AD" press 'role=button label=History' -s "Tab Bar"` and `"$AD" wait id=WorkoutHistoryButton-0 5000`. Confirm that its label contains `Reset Check`, then capture the list. If it doesn't, stop: you aren't on the seeded in-memory store.
- **Open the flow.** Run `"$AD" press 'role=button label=Settings' -s "Tab Bar"`, then `"$AD" scroll down --settle` until `id=SettingsDeleteLocalDataRow` is visible. `SettingsDeleteAccountRow` is absent while signed out. Run `"$AD" press id=SettingsDeleteLocalDataRow` and `"$AD" wait id=DeleteDataConfirmationField 5000`. The row itself is also labeled `Delete Local Data`, so waiting on that text proves nothing.
- **Confirmation gate.** `"$AD" get attrs id=DeleteDataConfirmButton` shows it disabled. Run `"$AD" fill id=DeleteDataConfirmationField "DELETE"`, and the button becomes enabled.
- **Delete.** Run `"$AD" press id=DeleteDataConfirmButton`. For `reset-success`, Settings returns with the `Settings` tab selected. Then `"$AD" press 'role=button label=History' -s "Tab Bar"` shows the empty state, and `WorkoutHistoryButton-0` is absent (`wait absent id=WorkoutHistoryButton-0 5000`).
- **Failure path.** With `--uitest-fail-local-reset-once`, run `"$AD" wait id=DeleteDataErrorMessage 5000`. Go back, and History still lists `WorkoutHistoryButton-0`. Retry the delete, and it succeeds.
- **Proof.** Capture History before, the confirmation screen with the button disabled and then enabled, Settings after, and History after.

## Gotchas

- Keep the in-memory store for this flow. Leaving out `--uitest-in-memory-store` puts the app on the simulator's saved store, and the reset then erases the dev app's real saved data. `--uitest-reset-persistent-store` deletes those store files at launch even when the in-memory flag is set.
- AGENTS.md → "High-risk changes" requires a PR that changes this flow to run its `BarosUITests` with `-only-testing:` (`testDeleteLocalDataReturnsToSettingsAfterReset`, `testFailedLocalResetPreservesHistoryAndAllowsRetry`). Driving it by hand adds evidence but doesn't replace those tests.
- The signed-in variant (account deletion) needs a real or simulated Clerk session (`--uitest-force-signed-in-auth --uitest-sync-owner issuer|ui_owner`) and is a separate flow.
