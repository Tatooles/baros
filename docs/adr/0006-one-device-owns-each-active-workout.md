# One device owns each Active Workout

Status: Accepted by Kevin on 2026-12-21 for the 2.0 Watch app (#464), with two
additions: the iPhone owns every Active Workout in 2.0, and the Watch keeps sets
it logs while the iPhone is out of reach.

## Decision

The 2.0 Watch app logs sets, and a later release runs a whole workout from the
Watch alone. Both the iPhone and the Watch can then act on the same Active
Workout. Each Active Workout has exactly one owning device at a time. The owning
device is a device, not the Current Owner account.

- **The owning device writes.** Only the owning device saves the Active Workout
  to its local store and drives its `ActiveWorkoutEngine`. The other device shows
  the owning device's state and sends it requests, such as "log this set" or
  "finish". The other device never saves the Active Workout itself.
- **Ownership moves only by an explicit handoff.** Losing contact with the owning
  device never moves ownership to the other device. The old owning device records
  durably that it gave up the workout before the new one changes it, so a restart
  midway can't leave both devices writing. A Health claim outstanding at handoff
  stays with the device that holds it. The workout's Health ledger entry moves
  with ownership, because a new owning device without it would record a second
  Health copy. Writer roles are relative to the device, so the move swaps
  `thisDevice` and `pairedDevice`.
- **The owning device is the Apple Health writer.** It records the workout's
  Health copy under ADR 0005, unless it hands that one write to the other device
  by claim, as 1.6 does. The Health ledger names writers by role,
  `thisDevice` and `pairedDevice`, so the same recorder runs on either device.
  PR #529 renames them from `iPhone` and `watch`.
- **A standalone Watch owns its workout.** A workout started on the Watch without
  the iPhone is owned by the Watch and stays local to the Watch until it is
  finished. Active Workouts still never sync (ADR 0004). The finished workout
  syncs like any other workout.

### In 2.0 the iPhone owns every Active Workout

The 2.0 Watch app logs sets by sending requests to the iPhone. It never owns an
Active Workout, so 2.0 needs no handoff. Moving ownership to the Watch waits for
the later release that runs a workout from the Watch alone. That release must
include the takeover described under "Consequences".

### Sets logged out of reach wait on the Watch

A set logged on the Watch while the iPhone is out of reach is not lost. The Watch
saves the request durably before it shows the set as logged, keeps it across a
restart, and sends it when the iPhone is back in reach. It keeps the request until
the iPhone confirms it. The iPhone applies each request at most once, so a resend
can't log a set twice.

The waiting request is not a second copy of the Active Workout. The iPhone is
still the only device that saves the workout.

### The 1.6 handshake is a narrow case

ADR 0005's "One writer per workout" fits this rule. In 1.6 the iPhone owns every
Active Workout. The Watch never owns one. It holds a claim only to write the
workout's Health copy. The claim and its attempt token are an explicit handoff of
that one write, recorded before the Watch can save. 2.0 extends the same rule from
the Health copy to the whole workout.

### Why one owning device

Two devices that both edit an Active Workout would need a merge rule for every
set. One device edits a set while the other deletes it. One device finishes while
the other logs a set. Each case is new code on the path that saves logged
workouts, where a wrong rule loses or overwrites sets. No existing merge covers
it, because Active Workouts never sync and the sync merge handles only finished
workouts. With one owning device, one `ActiveWorkoutEngine` stays the only path
that changes the workout, as ADR 0005 already requires.

### Consequences

- ADR 0005's "started here" rule infers that a workout active in the local store
  was started on this device. After a handoff, the workout is active on a device
  that didn't start it. The rule then reads "owned here".
- An owning device that is lost for good, such as a Watch that breaks
  mid-workout, strands its Active Workout: the other device can't finish or
  edit it. Recovering it needs a deliberate takeover the user confirms. This ADR
  leaves its design open, but a release can't let the Watch own a workout
  without it.

## Constraints

These facts were verified on 2026-12-04. They limit the design. They are not
decisions.

- PR #526 builds `BarosCore` for watchOS, so `ActiveWorkoutEngine` and the
  Apple Health policy can run on the Watch.
- `convex-swift` 0.8.2 ships its Rust library only for iOS, the iOS simulator,
  and macOS. 0.9.0 declares the same platforms (checked 2026-12-05). A
  standalone Watch can't use it and needs another sync route.
- The `clerk-ios` 1.7.4 package declares watchOS 10. Which of its products
  build for watchOS is unchecked.

## Open questions

- **A waiting request that no longer fits.** What happens to a set logged out of
  reach when the iPhone has since finished or discarded the workout, or deleted
  the exercise. 2.0 has to settle this before the Watch logs sets.
- **Sync route for a standalone Watch.** Convex's HTTP API behind the existing
  `SyncClient` protocol, or relaying finished workouts through the iPhone.
- **Watch sign-in.** How the Watch gets a Clerk session.
- **Handoff.** How a handoff runs, and what happens to a Health session that is
  recording when ownership moves.
- **Health copies a standalone Watch wrote.** Later edits and deletes on the
  iPhone reach a Health copy only through the iPhone's ledger entry for it, and
  the iPhone has none for a copy the Watch wrote alone. Either the Watch applies
  synced edits to its own copy, or the iPhone adopts the copy by its sync
  identifier.
- **A claim holder that becomes the owner.** `thisDevice` carries no claim
  token, so a device that takes ownership while holding the Health claim has no
  way yet to record the token its finish must match.
- **Takeover.** How the user claims a workout whose owning device is gone, and
  how the old device learns it lost ownership if it comes back.

## Not chosen

- **Both devices edit the same Active Workout and merge.** Every set would need
  conflict resolution, and a merge is harder to make safe for logged workouts
  than a single writer. See "Why one owning device".
