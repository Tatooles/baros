# App Store Submission Pack

This document is the operator source of truth for submitting Baros 1.0 to App Store Connect.

The [Baros authentication domain migration record](baros-auth-domain-migration-runbook.md) documents the completed production cutover and its final configuration.

## App Metadata

- App name: Baros: Workout Tracker
- Subtitle: Fast, private lifting log
- Primary category: Health & Fitness
- Pricing: Free
- Support URL: https://baros.fit/support
- Privacy Policy URL: https://baros.fit/privacy
- Support contact: support@tatooles.dev
- Copyright: 2026 Kevin Tatooles

## Store Listing

The description, promotional text, keywords, and screenshot set live in [`listing.json`](listing.json), which the release skill keeps in sync with App Store Connect and baros.fit. See `.agents/skills/release/LISTING.md`.

## Release Notes

App Store Connect "What's New in This Version" text. The highlights must match that release's in-app What's New sheet (`Baros/Features/LaunchExperience/WhatsNew/WhatsNewVersion<version>View.swift`), so update both together.

### 1.6

```text
Baros 1.6 brings your workouts to Apple Health and Apple Watch, with live heart rate and a rest countdown on your wrist.

• Save workouts to Apple Health. Turn this on in Settings to see finished workouts in Health and Fitness.
• Baros on Apple Watch. Start on iPhone and see your rest countdown, heart rate, and workout time on your wrist.
• Timed exercises. Log planks, hangs, and carries in minutes and seconds.

Also in this update
• See your heart rate in the workout header from your Apple Watch, AirPods Pro 3, or a Bluetooth strap.
• Check off each superset exercise separately. Rest starts when you finish the round.
• Add, swap, remove, reorder, or group exercises in a past workout.
• Start a repeat workout with the number of sets you last logged for each exercise.
```

### 1.5.1

```text
This update refreshes Baros's App Store page. The app is the same as 1.5.
```

### 1.5

```text
Baros 1.5 adds workout templates, supersets, and a clearer Records view.

• Workout templates: Save a workout as a template and start from it next time.
• Supersets: Group exercises so each round is checked and rested together.
• Records that tell the story: See your heaviest rep, your estimated 1RM over time, and the set behind each record.

Also in this update:
• Add, remove, and arrange several exercises at once in Edit Workout
• Drag around the Home ring to preview and open past workouts
• Start from pills say what each workout was and when you last did it
• Calmer, easier-to-read screens throughout
• Bug fixes and performance improvements
```

### 1.4

```text
Baros 1.4 adds the Year Ring Home, rest timers, and a dedicated Settings tab.

• Year Ring Home: Home now shows your training in Month and Year ring views, with Start from pills to repeat a recent workout.
• Rest timers: completing a set starts a rest countdown, also shown in the Workout Live Activity and minimized workout bar. Rest timers can be turned off in Settings.
• A dedicated Settings tab: Settings now has its own tab, replacing Profile.

Also in this update:
• Returning users see a signed-out reminder on Home and in History explaining that their workouts are safe
• Sync status shows when you're offline, even when no changes are waiting to sync
• Adding a set no longer opens the keyboard
• All RPE choices fit without scrolling, and tapping the selected choice clears it
• Reliability fixes for signing out and switching accounts, editing past workouts, and recovering from failed saves
• Clearer guidance for safely retrying account deletion after a cloud error
• Performance improvements
```

### 1.3

```text
Baros 1.3 brings smarter logging while you lift and a History that shows how far you've come.

• Records worth chasing: see your actual and estimated strength records in Exercise History, with the set behind each one.
• Find any workout: search your history and jump from an exercise straight to the workout where you did it.
• Smarter set logging: Baros suggests weight and reps from your earlier sets, and choosing an RPE completes the set.
• Swap exercises mid-workout: equipment taken? Swap an exercise without losing your place.

Also in this update:
• Create a new exercise right from search when adding or swapping
• Change the date of a completed workout and edit its exercise notes
• Choose light, dark, or system appearance
• Refreshed History screens
• Clearer sync status while offline
• The keyboard no longer jumps between fields on its own, so tap where you want to log next
• Bug fixes and performance improvements
```

## Age Rating Notes

Baros does not include user-generated public content, commerce, gambling, medical diagnosis, or regulated medical-device functionality. It is a workout logging utility and does not provide medical advice.

## App Privacy Worksheet

### On-device data

Signed-out users can keep their workout log on the device. Signing in can sync workouts recorded while signed out to that account.

With permission, Baros saves strength workouts to Apple Health and shows live heart rate. HealthKit measurements stay on the user's devices, outside Convex and Sentry. The Watch receives the active rest timer directly from the iPhone. Under [Apple's App Privacy guidance](https://developer.apple.com/app-store/app-privacy-details/), on-device processing alone does not count as collection.

### Data Linked to an Account

When a user signs in, Baros uses Clerk for authentication and Convex for account-scoped sync. Account-linked data can include:

- Email address or Apple private relay email used for authentication.
- Name, display name, and any Clerk profile metadata if enabled or provided.
- Authentication identifiers and session data processed by Clerk.
- Synced exercises, workout history, sets (including durations), templates, notes, and user settings stored in Convex.

For App Functionality, disclose Email Address, Name, and User ID for account features, Fitness for synced exercise and workout data, and Other User Content for free-form notes. These data types are linked to the signed-in account. The fitness data comes from the Baros log, independently of Apple Health permissions.

Nightly backups copy the Convex data to a private Cloudflare R2 bucket for 30 days. They hold the same data types for the same purpose, so they add nothing to the App Privacy answers.

A person can connect an AI assistant, such as Claude, to their account. It starts in the assistant, and they approve it on a sign-in screen that names what it can read and add. The assistant's company then receives synced exercises, workouts, sets, notes, templates, and the weight unit as the person asks for them, under its own terms. These are the Fitness and Other User Content types above, for the same purpose, so they add nothing to the App Privacy answers. Guideline 5.1.2(i) asks for disclosure and permission before sharing with third-party AI: the approval screen and the privacy policy cover both.

### Tracking

Baros does not use third-party advertising, cross-app tracking, or product analytics.

### Diagnostics

Apple, Clerk, Convex, Sentry, Vercel, and platform providers may process diagnostics needed to operate, secure, and troubleshoot Baros and its services. Production Baros builds use Sentry for crash data, app-hang/performance data, and other diagnostic data such as classified Durable Sync Failures.

Other Diagnostic Data also covers set-save errors and Apple Health operation results. Apple Health events report the recording device, outcome, and a fixed reason or save method. Baros strips the user from these events and excludes workout identifiers, workout dates, durations, and Health measurements.

Sentry diagnostic events may be linked to an account through the Pseudonymous Current Owner ID used to count distinct affected Current Owners. App Store Connect privacy answers must therefore disclose Crash Data, Performance Data, and Other Diagnostic Data as linked to the user for App Functionality. Baros does not use this data for tracking or product analytics and does not send Sentry raw account identifiers, email, name, authentication tokens, workout content, record identifiers, or request/response payloads.

## Review Notes Draft

Baros supports signed-out local workout logging. Account creation is optional and enables account-backed sync.

Reviewers can test the app by creating an account with email/password or Sign in with Apple. A disposable reviewer account can be created in production before submission; do not commit that password to the repo.

Important review paths:

1. Open the app and start a local workout.
2. Add exercises, sets, weights, and reps.
3. Finish the workout and view it in History.
4. Open Settings and confirm Export Workout History is present.
5. Sign in and confirm sync status is visible.
6. Open Settings > Privacy & Data and confirm account deletion is available for signed-in users.
7. Open Privacy Policy and Support links from Settings.

Production services:

- Clerk production issuer: https://clerk.baros.fit
- Clerk production associated domain: webcredentials:clerk.baros.fit
- Clerk production publishable key: pk_live_Y2xlcmsuYmFyb3MuZml0JA
- Convex production deployment URL: https://sensible-reindeer-16.convex.cloud

## Release Checklist

- Support site is deployed at https://baros.fit/support.
- Privacy policy is deployed at https://baros.fit/privacy.
- App Settings opens both URLs.
- Release bundle identifier is com.kevintatooles.LiftingLog.
- Release display name is Baros.
- Release build uses pk_live_Y2xlcmsuYmFyb3MuZml0JA.
- Release build uses webcredentials:clerk.baros.fit.
- Release build uses https://sensible-reindeer-16.convex.cloud.
- [x] App target includes PrivacyInfo.xcprivacy with required-reason API declarations, including UserDefaults usage, and archive/upload validation passes before App Store submission.
- App Store Connect discloses linked Crash Data, Performance Data, and Other Diagnostic Data for App Functionality before the Sentry-enabled build ships.
- The deployed privacy policy includes the Sentry crash and sync diagnostics disclosure.
- The Sentry project prevents IP-address storage, keeps server-side data scrubbing enabled, and includes the Baros-specific sensitive-field list: `ownerTokenIdentifier`, `owner_subject`, `authorization`, `session_token`, `email`, `workout_notes`, `set_notes`, `record_id`, `client_id`, `request_body`, and `response_body`.
- Sentry Spike Protection is enabled to protect the project quota from unexpected event spikes.
- The Sentry alert `Baros persistent sync failure` emails the maintainer on every trigger, for every event with `component=sync` and `outcome=failure`.
- The exact archive dSYM appears under the Sentry project's Debug Files before TestFlight testing begins.
- Final app icon ticket is complete before submission.
- App Store screenshots are final.
- [x] Export compliance answer is ready for standard HTTPS encryption use.
- Pricing and availability are set to Free and the intended launch regions.

## Production Smoke Test

Before submitting to App Review:

1. Install a Release or TestFlight-style build.
2. Create or sign into a disposable production account.
3. Complete one workout.
4. Confirm sync reaches production Convex.
5. Sign out and sign back in.
6. Confirm the completed workout is visible.
7. Export workout history.
8. Confirm account deletion is present in Settings.

If any step fails, document the blocker in issue 14 and do not submit to App Review.
