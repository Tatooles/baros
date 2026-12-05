# Baros

Baros records workouts locally and can connect owner-scoped data to cloud sync.

## Language

**Current Owner**:
The validated identity, if any, whose owner-scoped data the app may display and synchronize. Its lifecycle has three states: local-only, resolving, and active. While the app determines an identity, the current owner is resolving. If no signed-in identity owns the data, the app operates local-only.
A previously validated owner remains current during temporary revalidation when the signed-in identity has not changed. Its cached data remains visible, while cloud synchronization waits for successful validation.
While that owner is resolving, their local changes remain owner-scoped and queue for later synchronization.
An owner identified by the signed-in account may access and edit their local data while backend authentication is resolving; cloud synchronization remains paused.
Being offline does not clear the current owner. The owner and cached data remain available until the app confirms a sign-out or a different identity.
When the signed-in identity changes, the previous owner's data becomes inaccessible immediately while the new owner is resolving.
Clearing the current owner removes access to that owner's local data and cloud synchronization; it does not itself delete stored records. Removing local data after sign-out is a separate workflow.
_Avoid_: Sync Access, authentication state, sync state

**Unclaimed Local Data**:
Local data that has never been assigned to an owner. When someone begins in local-only mode and later signs in to a new account, unclaimed local data becomes theirs and uploads to that account. Data associated with a previous owner is not unclaimed and must never move to a different owner.
_Avoid_: Unowned data, hidden owner data

**Signed-Out Owner Data**:
Local data that still belongs to an owner while the app is local-only. It stays stored but out of view, and its presence means someone has signed in on this iPhone before, so Baros tells them they are signed out instead of treating them as new. A deliberate sign-out and an expired session are not distinguished. Deleting local data or the account removes it.
_Avoid_: Hidden owner data, returning-user data

**Active Workout**:
A workout in progress whose exercises and sets remain editable until the workout is finished or discarded.
_Avoid_: Workout draft, live session

**Workout Live Activity**:
A disposable iOS system presentation that mirrors a visible Active Workout for glanceable continuity and returns to that workout when selected. It never owns workout state.
_Avoid_: Live session, Dynamic Island workout, workout state

**Home**:
Baros's stable starting place for beginning or returning to a workout and reaching the rest of the app. Home remains available whether or not an Active Workout exists.
_Avoid_: Inactive Workout screen, dashboard

**Exercise Performance**:
A completed workout in which an exercise has at least one completed set. It belongs to one exact completed workout regardless of matching title or date, and an exercise counts at most once per workout even when it appears more than once.
_Avoid_: Completed set count, exercise appearance

**Exercise Note**:
A note attached to one exercise occurrence within a workout. Separate occurrences of the same exercise have independent Exercise Notes.
_Avoid_: Exercise library note, reference note, set note

**Heaviest Rep**:
The greatest positive recorded load lifted for at least one completed repetition in a finished workout, for an exercise and matching equipment. Warmup, working, drop, and failure sets can qualify.
_Avoid_: Actual 1RM, actual maximum

**Estimated 1RM**:
An estimate of a one-repetition maximum from an exercise's eligible completed working or failure sets with matching equipment; a set of more than ten repetitions counts as ten. It describes recorded performance without adjusting for effort and does not establish what the person can currently lift.
_Avoid_: Actual 1RM, predicted ability

**Durable Sync Failure**:
A sync problem that Baros already classifies as a failed outbox push, incomplete remote pull, safely mapped sync error, or owner-boundary problem. It warrants an external technical report without workout content or Current Owner identity.
_Avoid_: Sync error, Sentry event, persistent error

**Transient Sync Condition**:
A temporary condition, such as being offline or having a resolving Current Owner, that does not mean synchronization is durably stuck.
_Avoid_: Transient error, network error, sync failure

**Unfinished Sync Work**:
Local changes that Baros knows have not completed cloud synchronization. The changes are already saved locally and remain eligible for a later synchronization attempt.
_Avoid_: Unsaved data, offline data, sync failure

**Pseudonymous Current Owner ID**:
A stable one-way code that lets Baros count distinct Current Owners in diagnostics without sending a raw account identifier, name, or email address. It is cleared when the Current Owner changes or signs out.
_Avoid_: User ID, owner token, account ID

**Connected Assistant**:
A third-party AI chat app, such as ChatGPT or Claude, that a person has linked to their Baros account so it can read their training data and add new items, such as templates. It is outside Baros; any assistant built into Baros is a different thing.
_Avoid_: AI assistant, connector, connected app, MCP client

**Assistant Connection**:
One person's approved link between their Baros account and one Connected Assistant. It always acts as exactly one Current Owner, fixed when the person approves it, and ends when they disconnect it or delete their account.
_Avoid_: Connector, integration, grant, OAuth token
