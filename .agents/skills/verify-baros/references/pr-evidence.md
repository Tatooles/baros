# PR evidence

Read this only when you're packaging proof for a pull request: before/after screenshots, a screen recording, and getting them into the PR. Verifying the change itself is in [../SKILL.md](../SKILL.md); do that first. The PR template says which evidence a change needs.

`S` below is `.agents/skills/verify-baros/scripts`.

## Before and after

Capture the same steps on the code before the branch and on the branch itself, on one device with the same launch arguments. Build the "before" side in its own worktree and derived-data folder, so this checkout and its build stay untouched:

```sh
BASE="$("$S/base-worktree.sh" <scratchpad>/baros-base)"   # merge base of HEAD and origin/main
BEFORE_APP="$("$S/build.sh" <scratchpad>/dd-before "$BASE")"
AFTER_APP="$("$S/build.sh" <scratchpad>/dd-after)"
RUN=<scratchpad>/verify-baros/$(date +%Y%m%d-%H%M%S)-<feature>-before-after
```

`build.sh` from this checkout builds either side, even when the base predates the skill.

1. Put the recipe's commands in a scratch script that takes `$AD` and an output folder, so both sides run identical steps.
2. **Before:** `"$AD" install com.kevintatooles.LiftingLog.dev "$BEFORE_APP"`, then `"$S/doctor.sh" <udid> "$BEFORE_APP"`. The doctor compares the build with the checkout it came from. Run the script into `"$RUN/before-$(cut -d' ' -f1 <scratchpad>/dd-before/baros-verify-source.txt)"`.
3. **After:** install `"$AFTER_APP"`, run the doctor, and run the same script into `"$RUN/after-<its commit>"` from `dd-after`.
4. In the run's `README.txt`, give each side's full source stamp. The second field is a hash of uncommitted app changes. `da39a3ee5e6b` means there were none; any other value means the build includes uncommitted work, so say that.
5. Remove the worktree when you're done: `git worktree remove --force "$BASE"`. If the scratchpad was already cleared, run `git worktree prune` instead.

If the base build lacks a launch argument or ID that the recipe uses, the "before" run stops at that step. Report the failure as part of the comparison rather than dropping the step from the "after" run.

## Recordings

For changes to motion, timing, gestures, or navigation:

```sh
"$AD" record start --scope device "$EVIDENCE/run.mp4" --hide-touches
# drive the flow
"$AD" record stop
"$S/prepare-video.sh" "$EVIDENCE/run.mp4"
"$AD" record contact-sheet "$EVIDENCE/run.mp4" --out "$EVIDENCE/run-sheet.png"
```

- **Always run `prepare-video.sh`.** Raw simulator recordings are full resolution, so length alone doesn't keep them small. On an iPhone 18 Pro, a 26-second log-workout run made a 14.6 MB MP4, and a 92-second run made 14.9 MB. Both were over GitHub's 10 MB limit. Keep clips short anyway, to show only the behavior in question.
- **`--hide-touches`** skips the touch-dot overlay. Without it, `record stop` on the 92-second run spent 70 seconds on the overlay, then printed `Overlay warning` and returned the raw video. Leave the flag off only when the taps themselves are the point. Per `help record`, a lower `--fps` speeds up the overlay.
- **`prepare-video.sh`** writes `run-pr.mp4` and `run.gif` beside the input, each under 9 MB. This Mac has no ffmpeg, so it uses `avconvert`, which ships with macOS, and `video-to-gif.swift` (AVFoundation and ImageIO). It stepped the 26-second clip down to a 6.2 MB MP4 and a 1.0 MB, 360-pixel GIF at 5 fps.
- **`record contact-sheet`** decodes the frames where the screen changed into one PNG labeled with timestamps. Read it to confirm the recording shows what you claim before you upload it. To make a screenshot smaller, run `sips -Z 500 in.png --out small.png`.

## Uploading to the PR

GitHub hosts files as `user-attachments` only when you drag them into the PR description or a comment in the web editor. Use that when you're driving a browser signed in to github.com. Otherwise, or when that upload fails, put them in a secret gist, as past Baros PRs have done:

```sh
"$S/pr-evidence.sh" upload "PR #<n> evidence" <files>...
```

It prints an `<img>` tag or link for each file, pinned to the gist commit. Paste them into the PR's evidence section with `gh pr edit <n> --body-file <file>`. Gists are flat, so give files unique names first, such as `before-02-set-filled.png` and `after-02-set-filled.png`. Images and GIFs from a gist render inline. An MP4 shows only as a link, because GitHub plays inline only the videos it hosts, so pair each MP4 with its GIF.

Then confirm the evidence renders:

```sh
"$S/pr-evidence.sh" check <n>
```

This reads the PR body as GitHub's Markdown renderer outputs it, so a broken tag or table drops its images. It then fetches every image the rendered body references. Any image that isn't a `200` image response fails.

## Scripts

| Script | Use |
| --- | --- |
| `base-worktree.sh <dir> [<ref>]` | Checks out the merge base of HEAD and `<ref>` (default `origin/main`) as a detached worktree for a "before" build, and prints its path. |
| `prepare-video.sh <recording.mp4>` | Writes a PR-sized `-pr.mp4` and `.gif` under 9 MB each, with no ffmpeg. |
| `video-to-gif.swift <in.mp4> <out.gif> [fps] [width]` | The GIF encoder `prepare-video.sh` calls. Run it with `swift` to choose a frame rate or width. |
| `pr-evidence.sh upload <title> <files>...` / `check <pr>` | Hosts evidence in a secret gist and prints Markdown, or confirms a PR's images render. |
