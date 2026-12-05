# Pull request evidence

This file says which screenshots and recordings a PR needs, and how to capture, attach, and check them. They go in the PR template's `## Verification` section.

## What a PR needs

- **UI or visual changes:** before/after screenshots. For a new screen or state, screenshots of it.
- **Motion, timing, gestures, navigation, or other interactions:** a short screen recording of the changed behavior, with a GIF of it.
- **Presentation files changed with nothing visible:** no media. Say why in `## Verification`.

Build and test success don't replace these. Capture from the running app after the last relevant change. Label every capture with the device, iOS version, and commit, such as "iPhone 17 (iOS 27 slot 1), iOS 27.2, `a11ffb30`". Never commit PR screenshots or recordings to the repo.

Use the `verify-baros` skill ([`.agents/skills/verify-baros/SKILL.md`](../.agents/skills/verify-baros/SKILL.md)) to get a device, drive the app, and take screenshots and recordings. The steps below add what only a PR needs.

## Before and after

Run the same steps on one device with the same launch arguments, once on the commit the branch started from and once on the branch. Build the "before" side in its own worktree and derived-data folder, so your checkout stays untouched:

```sh
BASE="$(scripts/pr-evidence/base-worktree.sh <scratchpad>/baros-base)"
BEFORE_APP="$(.agents/skills/verify-baros/scripts/build.sh <scratchpad>/dd-before "$BASE")"
AFTER_APP="$(.agents/skills/verify-baros/scripts/build.sh <scratchpad>/dd-after)"
```

`base-worktree.sh` checks out the merge base of `HEAD` and `origin/main` and prints its path.

1. Write the steps as a scratch script that takes `$AD` and an output folder, so both sides run the same commands.
2. Install `$BEFORE_APP`, run `doctor.sh <udid> "$BEFORE_APP"`, and run the script into a `before` folder.
3. Install `$AFTER_APP`, run `doctor.sh <udid> "$AFTER_APP"`, and run the script into an `after` folder.
4. Label each side with the commit in the first field of its `baros-verify-source.txt`, in `dd-before` or `dd-after`. If the second field isn't `da39a3ee5e6b`, that build includes uncommitted changes. Say so in its label.
5. Remove the worktree with `git worktree remove --force "$BASE"`.

If the "before" build lacks a launch argument or ID that the steps use, its run stops at that step. Say so in the comparison, and keep the step in the "after" run.

## Recordings

GitHub plays only videos it hosts, so a recording uploaded to a gist shows as a link. Make a GIF of it to show inline, and check the recording before you upload it:

```sh
scripts/pr-evidence/video-to-gif.swift "$EVIDENCE/run.mp4" "$EVIDENCE/run.gif"
"$AD" record contact-sheet "$EVIDENCE/run.mp4" --out "$EVIDENCE/run-sheet.png"
```

- The contact sheet puts the frames where the screen changed into one PNG. Look at it to confirm the recording shows what you claim.
- Keep clips to the changed behavior. If the GIF is too large to load quickly, lower its frame rate or width: `video-to-gif.swift <in> <out> [fps=5] [width=360]`.

## Attaching to the PR

Upload the files to a secret gist:

```sh
scripts/pr-evidence/pr-evidence.sh upload "PR #<n> evidence" <files>...
```

It prints an `<img>` tag or link for each file, pinned to the gist commit. Paste them into the PR body. Gists are flat, so give files unique names first, such as `before-02-set-filled.png` and `after-02-set-filled.png`. Anyone with the link can view a secret gist.

If you're driving a browser signed in to github.com, you can drag the files into the PR description instead. GitHub then hosts them and plays videos inline, up to 10 MB per file.

## Checking it renders

After you save the PR body, run:

```sh
scripts/pr-evidence/pr-evidence.sh check <n>
```

It reads the PR body as GitHub renders it, so a broken tag or table that drops its images shows up. Then it fetches every image in the body. It fails on any image that doesn't return `200` and an image type.
