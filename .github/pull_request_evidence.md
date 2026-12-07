# Pull request evidence

This file says which screenshots and recordings a PR needs, and how to capture and attach them. They go in the PR template's `## Verification` section.

## What a PR needs

- **UI or visual changes:** before/after screenshots. For a new screen or state, screenshots of it.
- **Motion, timing, gestures, navigation, or other interactions:** a short screen recording of the changed behavior, with a GIF of it.
- **Presentation files changed with nothing visible:** no media. Say why in `## Verification`.

Build and test success don't replace these. Capture from the running app after the last relevant change. Label each capture with the device and iOS version, such as "iPhone 17 (iOS 27 slot 1), iOS 27.2", and label before/after pairs "Before (`main`)" and "After". Never commit PR screenshots or recordings to the repo.

Use the `verify-baros` skill ([`.agents/skills/verify-baros/SKILL.md`](../.agents/skills/verify-baros/SKILL.md)) to get a device, drive the app, and take screenshots and recordings. The steps below add what only a PR needs.

## Before and after

Run the same steps on one device with the same launch arguments, once on the commit the branch started from and once on the branch. Check out the "before" commit in its own worktree, and build each side with its own copy of `build.sh`:

```sh
git fetch origin main
BASE=<scratchpad>/baros-base
git worktree add --detach "$BASE" "$(git merge-base HEAD origin/main)"
BEFORE_APP="$("$BASE/.agents/skills/verify-baros/scripts/build.sh" <scratchpad>/dd-before)"
AFTER_APP="$(.agents/skills/verify-baros/scripts/build.sh <scratchpad>/dd-after)"
```

1. Write the steps as a scratch script that takes `$AD` and a file prefix, and saves every capture in one folder as `<prefix><step>.png`. Both sides then run the same commands, and their files have different names.
2. Install `$BEFORE_APP`, run `AD_SESSION=<agentDevice.session> "$BASE/.agents/skills/verify-baros/scripts/doctor.sh" <udid> "$BEFORE_APP"`, and run the script with the prefix `before-`.
3. Install `$AFTER_APP`, run `AD_SESSION=<agentDevice.session> .agents/skills/verify-baros/scripts/doctor.sh <udid> "$AFTER_APP"`, and run the script with the prefix `after-`.
4. Remove the worktree with `git worktree remove --force "$BASE"`.

If the "before" build lacks a launch argument or ID that the steps use, its run stops at that step. Say so in the comparison, and keep the step in the "after" run.

## Recordings

GitHub plays only videos it hosts, so a recording uploaded to a gist shows as a link. Make a GIF of it to show inline, and check the recording before you upload it:

```sh
scripts/pr-evidence/video-to-gif.swift "$EVIDENCE/run.mp4" "$EVIDENCE/run.gif"
"$AD" record contact-sheet "$EVIDENCE/run.mp4" --out "$EVIDENCE/run-sheet.png"
```

- For a before/after pair, give recordings the same prefix as the screenshots, such as `before-run.mp4` and `after-run.mp4`, so the second doesn't overwrite the first.
- The contact sheet puts the frames where the screen changed into one PNG. Look at it to confirm the recording shows what you claim.
- Keep clips to the changed behavior. If the GIF is too large to load quickly, lower its frame rate or width: `video-to-gif.swift <in> <out> [fps=5] [width=360]`.

## Attaching to the PR

Upload the files to a secret gist:

```sh
scripts/pr-evidence/upload.sh "PR #<n> evidence" <files>...
```

It prints an `<img>` tag or link for each file. Paste them into the PR body. Gists are flat, so it refuses two files with the same name, ignoring case. Anyone with the link can view a secret gist.

If you're driving a browser signed in to github.com, you can drag the files into the PR description instead. GitHub then hosts them and plays videos inline, up to 10 MB per file.

After you save the PR body, open the PR and check that every image shows.
