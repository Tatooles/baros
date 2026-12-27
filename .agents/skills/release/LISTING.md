# Listing

The **listing** is what someone sees before installing Baros: the App Store description, promotional text, keywords, and screenshots, and the app screens on baros.fit. `docs/release/listing.json` is its single source of truth. Both outputs are generated from it and from the app's own screens, so the listing always shows the build that ships.

The pipeline:

- `MarketingScreenshotTests` (a UI test that runs only through the capture script) drives the app to each shot's screen on data from `MarketingScreenshotSeeder` (`--uitest-seed-marketing`): a year of push, pull, legs, and full-body training counted back from today, with templates and supersets.
- `scripts/capture-screens.sh` runs those tests with a 9:41 status bar and writes `<shot>.png` per shot. It then runs `capture-set.sh` against the same Debug build with fresh in-memory marketing data. It records the third bench set in Push Day and exports a silent H.264 loop and its first frame for baros.fit.
- `scripts/capture-watch.sh` builds the Watch companion and captures its workout screen with sample data. The generated `watch.png` goes to baros.fit.
- `pnpm -C SupportSite listing-assets` frames the captures into the App Store set (1320×2868, for the 6.9" slot) and records each image's MD5 in `docs/release/listing-approved.json`. It copies the Watch captures in `raw/watch/` to `app-store/watch/` unframed and records them there too; without any, the approved Watch set stands. It also writes the baros.fit screenshots, video and poster to `SupportSite/src/assets`, and their hashes to `SupportSite/tests/approved-assets.json`. It needs SF Pro Display installed and stops without it. The site build then re-encodes the images as WebP and gives every file a hashed name.
- `node scripts/asc.mjs listing <version>` compares App Store Connect with `listing.json`. With `--screenshots <dir> --apply` it uploads only the approved images, in order: `<dir>/*.png` to the iPhone slot and `<dir>/watch/*.png` to the Apple Watch slot.
- `SupportSite/tests/listing.test.mjs` checks on every PR that the text fits Apple's limits, every shot has a capture test, and the approved MD5s cover the shot list.

Work in `.build/listing/<version>/` (gitignored, and it outlives the session): `raw/` for captures, `app-store/` for the framed set.

## 1. Decide what changes

Start right after step 1 fixes the base; the capture runs in the background while scope and What's New proceed. From the base range's `release-diff.mjs` output and this release's What's New copy:

- **Text**: every What's New highlight appears in the description, and the promotional text names this release's headline features (`New in Baros <version>: …`). Keywords change only on Kevin's request.
- **Shots**: a headline feature with no shot gets one, replacing the weakest when the set already holds 10. A headline is two lines that say only what the screen shows, with `glowX` alternating sides. A new shot needs a test in `MarketingScreenshotTests` that calls `capture("<id>")`, plus seed data if its screen needs it.
- **Watch**: recapture both Watch screens when the range changes what they show (`BarosWatch`, or the Watch logic in `BarosCore/Sources/BarosCore/AppleHealth`). Otherwise the approved Watch set stands, and step 6 still needs its files in `app-store/watch/`: copy them from the listing PR that approved them.
- **Recapture** whenever the range touches app UI (`Baros/Features`, `Baros/Shared`, `Baros/App`) or the Watch app (`BarosWatch`), the logic behind either app (`BarosCore/Sources`), the seeder, the capture tests or scripts, or the shots, site video or Watch image in `listing.json`. Otherwise the current approved set stands.

**Done when** `listing.json` names every headline feature and you know whether to recapture.

## 2. Capture and generate

Capture the code that ships. When `git diff --stat <base> origin/main -- Baros BarosWatch BarosCore/Sources ':!BarosCore/Sources/BarosCore/App/AppReleaseCatalog.swift'` is empty (version bumps only touch the catalog), capture on `main`. Otherwise (a pinned build or a patch behind newer UI), capture in a scratch worktree at the base with the capture tooling cherry-picked onto it: `git log --format='%h %s' <base>..origin/main -- BarosCore/Sources/BarosCore/Persistence/MarketingScreenshotSeeder.swift Baros/Core/Persistence/MarketingScreenshotSeeder.swift BarosUITests/MarketingScreenshotTests.swift .agents/skills/release/scripts/capture-watch.sh` lists the capture commits the base lacks. Skip "refactor: move non-UI logic into the BarosCore package" (#385): it moves the whole app, not just the seeder, and on a base from before it the seeder lives at `Baros/Core/Persistence/`. A release fix that changes UI after approval means recapturing the affected shots and clip and approving them again.

Use the iPhone 17 Pro pool device for the minimum-OS listing captures. Follow `AGENTS.md` and the verify-baros skill to check ownership, then use `device_list` and `device_open`. Set `AD` to the returned `agentDevice.command` path bound to that UUID. Put FFmpeg with libx264 on PATH. Run from the repository root, then follow verify-baros cleanup to close your session and release the device, including on failure.

```sh
# On Apple Silicon without FFmpeg, keep the encoder local to this checkout.
if ! command -v ffmpeg >/dev/null && [ "$(uname -m)" = arm64 ]; then
  npm install --prefix .build/listing/tools --no-save --ignore-scripts @ffmpeg-installer/darwin-arm64@4.1.5
  chmod u+x .build/listing/tools/node_modules/@ffmpeg-installer/darwin-arm64/ffmpeg
  export PATH="$PWD/.build/listing/tools/node_modules/@ffmpeg-installer/darwin-arm64:$PATH"
fi
.agents/skills/release/scripts/capture-screens.sh <iPhone 17 Pro UUID> .build/listing/<version>/raw "$AD"
```

Close the iPhone session and release its device before capturing the Watch. Check ownership per `AGENTS.md`. Use the reserved 46 mm Watch pool UUID for both commands. In T3, use the direct simulator script only when authorized for Watch capture. Release the Watch as soon as capture finishes, even on failure.

```sh
xcrun simctl bootstatus <Watch UUID> -b
.agents/skills/release/scripts/capture-watch.sh <Watch UUID> .build/listing/<version>/raw
```

For new App Store Watch screens, capture the second one before releasing the Watch. Simulator screenshots carry an alpha channel, which `listing-assets` refuses here, so write each one with `ffmpeg -i <screenshot> -pix_fmt rgb24 <output>`:

- `raw/watch/01-rest.png`: from the script's `raw/watch.png`;
- `raw/watch/02-recording.png`: from the same app launched with `--uitest-watch-recording` alone, between rests.

Then generate every output from the same capture directory.

```sh
pnpm -C SupportSite install
pnpm -C SupportSite listing-assets .build/listing/<version>/raw .build/listing/<version>/app-store
```

Inspect every framed image at full size and at thumbnail size. Each screen should be in the state its headline claims (a rest timer running, a superset round checked), the data should look like a real lifter's, nothing should clip under the frame, and no debug-only UI should show. Fix a bad shot in its test or the seeder and rerun. Never edit an image by hand: `asc.mjs` uploads only files whose MD5 the generator recorded.

Watch the clip on the homepage at phone and desktop widths. Confirm the frame starts with two completed sets, the third changes from 5 to 6 reps at 205 lb, and the check starts the rest timer. Check the loop, poster, crop and Last time switch. A missing or incorrect recording needs a new capture before approval. Keep the MP4 and poster out of the App Store directory.

Inspect the Watch section on mobile and desktop. The Debug fixture shows a Rest countdown, a sample heart rate of 132 BPM, elapsed time and End. This verifies the screen only. For a patch pinned to a build without a Watch companion, use that version’s listing and capture tools.

**Done when** the clip and every shot pass that inspection and `pnpm -C SupportSite test` passes.

## 3. ⛔ Approval

Show Kevin every framed image inline in order, both Watch images, the baros.fit images and loop, and the text changes. `node scripts/asc.mjs listing <live version>` prints the App Store side next to `listing.json`. Repeat steps 1–2 until he approves.

## 4. Two PRs

Open both with the `file-pr` skill. Keep the App Store images out of the repo; they go to App Store Connect.

- **Listing PR**: `listing.json`, `listing-approved.json`, and any test or seed changes. Upload the approved Watch images to its description so a later release can reuse them. Merge it once checks are green. Step 6 uploads from `main`.
- **Site PR**: the baros.fit JPEGs, MP4 and Watch PNG in `SupportSite/src/assets`, and `SupportSite/tests/approved-assets.json`, with before/after images per `AGENTS.md`. Update an existing site PR for this version if one is open. Its description says to merge when `<version>` is live. Step 9 merges it with the release, so baros.fit changes when the App Store does.

**Done when** the listing PR is merged and the site PR is open with green checks.

## Between releases

Promotional text is the one field a live version accepts. To change it, merge the new text into `listing.json` and run `node scripts/asc.mjs listing <live version> --apply`, which leaves everything else alone. Every other field waits for the next version.
