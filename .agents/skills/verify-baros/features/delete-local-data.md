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

- Launch with this command, so the in-memory store is fixed in place. The only flag you may add is the `reset-failure` flag below. Never add `--uitest-reset-persistent-store`:

  ```sh
  "$AD" open com.kevintatooles.LiftingLog.dev --relaunch \
    --launch-args=--uitest-in-memory-store --launch-args=--uitest-force-signed-out-auth \
    --launch-args=--uitest-skip-first-run-experience --launch-args=--uitest-reset-app-appearance \
    --launch-args=--uitest-reset-exercise-picker-sort --launch-args=--uitest-reset-home-ring-period \
    --launch-args=--uitest-reset-signed-out-reminder --launch-args=--uitest-enable-rpe \
    --launch-args=--uitest-seed-completed-bench-workout --launch-args="Reset Check" || exit 1
  ```

  If `open` fails, stop: an earlier launch on the saved store may still be on screen. Then `"$AD" wait id=HomeTitle 15000` must pass before you continue.
- For `reset-failure`, also add `--launch-args=--uitest-fail-local-reset-once` to that command.

- **See the data first.** Run `"$AD" press 'role=button label=History' -s "Tab Bar"` and `"$AD" wait id=WorkoutHistoryButton-0 5000`. Confirm that its label contains `Reset Check`, then capture the list. That proves the seed ran. Only the launch command above proves the store is in memory, because the seed also writes to the saved store when the in-memory flag is missing.
- **Open the flow.** Run `"$AD" press 'role=button label=Settings' -s "Tab Bar"`, then `"$AD" scroll down --settle` until `id=SettingsDeleteLocalDataRow` is visible. `SettingsDeleteAccountRow` is absent while signed out. Run `"$AD" press id=SettingsDeleteLocalDataRow` and `"$AD" wait id=DeleteDataConfirmationField 5000`. The row itself is also labeled `Delete Local Data`, so waiting on that text proves nothing.
- **Confirmation gate.** `"$AD" get attrs id=DeleteDataConfirmButton` shows it disabled. Run `"$AD" fill id=DeleteDataConfirmationField "DELETE"`, and the button becomes enabled.
- **Delete.** Run `"$AD" press id=DeleteDataConfirmButton`. The reset runs asynchronously. For `reset-success`, `"$AD" wait absent id=DeleteDataConfirmButton 5000` and `"$AD" wait id=SettingsEnvironmentBadge 5000` pass, with the `Settings` tab selected. Then `"$AD" press 'role=button label=History' -s "Tab Bar"` shows the empty state, and `WorkoutHistoryButton-0` is absent (`wait absent id=WorkoutHistoryButton-0 5000`).
- **Failure path.** With `--uitest-fail-local-reset-once`, run `"$AD" wait id=DeleteDataErrorMessage 5000`. Go back, and History still lists `WorkoutHistoryButton-0`. Retry the delete, and it succeeds.
- **Proof.** Capture History before, the confirmation screen with the button disabled and then enabled, Settings after, and History after.

## Gotchas

- Keep the in-memory store for this flow. Leaving out `--uitest-in-memory-store` puts the app on the simulator's saved store, and the reset then erases the dev app's real saved data. `--uitest-reset-persistent-store` deletes those store files at launch even when the in-memory flag is set.
- AGENTS.md → "High-risk changes" requires a PR that changes this flow to run its `BarosUITests` with `-only-testing:` (`testDeleteLocalDataReturnsToSettingsAfterReset`, `testFailedLocalResetPreservesHistoryAndAllowsRetry`). Driving it by hand adds evidence but doesn't replace those tests.
- The signed-in variant (account deletion) needs a real or simulated Clerk session (`--uitest-force-signed-in-auth --uitest-sync-owner issuer|ui_owner`) and is a separate flow.
