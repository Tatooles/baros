# Pull request evidence

Which screenshots and recordings a PR needs, and how to capture, attach, and check them. They go in the PR template's `## Verification` section.

## What a PR needs

- **UI or visual changes:** before/after screenshots. For a new screen or state, screenshots of it.
- **Motion, timing, gestures, navigation, or other interactions:** a short screen recording of the changed behavior.
- **Presentation files changed with nothing visible:** no media. Say why in `## Verification`.

Build and test success don't replace these. Capture from the running app after the last relevant change. Label every capture with the device, iOS version, and commit, such as "iPhone 17 (iOS 27 slot 1), iOS 27.2, `a11ffb30`". Never commit PR-only screenshots or recordings to the repo, including `.github/pr-assets/`.

Driving the app on a simulator (getting a free device, launching, tapping, taking a screenshot or recording) is the `verify-baros` skill ([`.agents/skills/verify-baros/SKILL.md`](../.agents/skills/verify-baros/SKILL.md)). Verify the change there first, then come back here.

`S` below is `scripts/pr-evidence`, and `B` is `.agents/skills/verify-baros/scripts`.

## Before and after

Capture the same steps on the code before the branch and on the branch itself, on one device with the same launch arguments. Build the "before" side in its own worktree and derived-data folder, so your checkout and its build stay untouched:

```sh
BASE="$("$S/base-worktree.sh" <scratchpad>/baros-base)"   # merge base of HEAD and origin/main
BEFORE_APP="$("$B/build.sh" <scratchpad>/dd-before "$BASE")"
AFTER_APP="$("$B/build.sh" <scratchpad>/dd-after)"
RUN=<scratchpad>/verify-baros/$(date +%Y%m%d-%H%M%S)-<feature>-before-after
```

1. Put the steps in a scratch script that takes `$AD` (the `agent-device` command from `device_open`) and an output folder, so both sides run identical commands.
2. **Before:** `"$AD" install com.kevintatooles.LiftingLog.dev "$BEFORE_APP"`, then `"$B/doctor.sh" <udid> "$BEFORE_APP"`, which checks the build against the checkout it came from. Run the script into `"$RUN/before-$(cut -d' ' -f1 <scratchpad>/dd-before/baros-verify-source.txt)"`.
3. **After:** install `"$AFTER_APP"`, run the doctor, and run the same script into `"$RUN/after-<its commit>"` from `dd-after`.
4. Take each side's commit from `baros-verify-source.txt`. Its second field hashes uncommitted app changes: `da39a3ee5e6b` means there were none, and any other value means the build includes uncommitted work, so say that next to the label.
5. Remove the worktree when you're done: `git worktree remove --force "$BASE"`. If the scratchpad was already cleared, run `git worktree prune` instead.

If the base build lacks a launch argument or ID that the steps use, the "before" run stops at that step. Report that in the comparison rather than dropping the step from the "after" run.

## Recordings

Record with `--hide-touches`, then shrink:

```sh
"$AD" record start --scope device "$EVIDENCE/run.mp4" --hide-touches
# drive the flow
"$AD" record stop
"$S/prepare-video.sh" "$EVIDENCE/run.mp4"
"$AD" record contact-sheet "$EVIDENCE/run.mp4" --out "$EVIDENCE/run-sheet.png"
```

- **Always run `prepare-video.sh`.** Raw simulator recordings are full resolution, so a short clip can still be too big: 26 seconds of the log-workout flow on an iPhone 18 Pro was 14.6 MB, over GitHub's 10 MB limit. It writes `run-pr.mp4` and `run.gif` beside the input, each under 9 MB, using `avconvert` (ships with macOS) and `video-to-gif.swift`, because this Mac has no ffmpeg. That clip came out at 6 to 7 MB as MP4 (the encoder varies between runs) and 1.0 MB as a GIF.
- **`--hide-touches`** skips the tap markers. Without it, `record stop` spent 70 seconds drawing them on a 92-second clip, then gave up and returned the raw video. Leave it off only when the taps themselves are the point.
- **`record contact-sheet`** puts the frames where the screen changed into one PNG. Look at it to confirm the recording shows what you claim before you upload it.
- Keep clips to the behavior in question. To shrink a screenshot, run `sips -Z 900 in.png --out small.png`.

## Attaching to the PR

GitHub hosts files itself (`user-attachments`) only when you drag them into the PR description or a comment in the web editor. Do that when you're driving a browser signed in to github.com. Otherwise, or when that upload fails, put them in a secret gist:

```sh
"$S/pr-evidence.sh" upload "PR #<n> evidence" <files>...
```

It prints an `<img>` tag or link for each file, pinned to the gist commit, to paste into the PR body. Gists are flat, so give files unique names first, such as `before-02-set-filled.png` and `after-02-set-filled.png`. Images and GIFs from a gist show inline. An MP4 shows only as a link, because GitHub plays only videos it hosts, so pair each MP4 with its GIF.

## Checking it renders

After the body is saved, run:

```sh
"$S/pr-evidence.sh" check <n>
```

It reads the PR body as GitHub renders it, so a broken tag or table that drops its images shows up, then fetches every image the body references. Any image that doesn't return `200` and an image type fails.
