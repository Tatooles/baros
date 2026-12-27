import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { access, readFile } from "node:fs/promises";
import { test } from "node:test";

const repo = new URL("../../", import.meta.url);
const read = async (path) => readFile(new URL(path, repo), "utf8");
const listing = JSON.parse(await read("docs/release/listing.json"));
const approved = JSON.parse(await read("docs/release/listing-approved.json"));
const approvedAssets = JSON.parse(await read("SupportSite/tests/approved-assets.json"));
const captureTests = await read("BarosUITests/MarketingScreenshotTests.swift");

test("listing text fits App Store Connect limits", () => {
  assert.ok(listing.description.length <= 4000, `description is ${listing.description.length} characters`);
  assert.ok(listing.promotionalText.length <= 170, `promotional text is ${listing.promotionalText.length} characters`);
  assert.ok(listing.keywords.length <= 100, `keywords are ${listing.keywords.length} characters`);
});

test("every shot has a two-line headline that fits the frame", () => {
  assert.ok(listing.shots.length >= 1 && listing.shots.length <= 10, "the 6.9-inch slot holds 1 to 10 screenshots");
  assert.equal(new Set(listing.shots.map((s) => s.id)).size, listing.shots.length, "shot ids are unique");
  for (const shot of listing.shots) {
    assert.equal(shot.headline.length, 2, `${shot.id} headline has two lines`);
    for (const line of shot.headline) assert.ok(line.length <= 24, `${shot.id}: "${line}" is over 24 characters`);
  }
});

test("each shot is captured by exactly one MarketingScreenshotTests test", () => {
  const captured = [...captureTests.matchAll(/capture\("([a-z-]+)"\)/g)].map((m) => m[1]);
  assert.deepEqual([...captured].sort(), listing.shots.map((s) => s.id).sort());
});

test("the approved App Store images match the shot list", () => {
  const expected = listing.shots.map((s, i) => `${String(i + 1).padStart(2, "0")}-${s.id}.png`);
  assert.deepEqual(Object.keys(approved.appStore), expected, "rerun listing-assets after changing shots");
});

test("the approved Watch images are the two the App Store shows", () => {
  assert.deepEqual(Object.keys(approved.appStoreWatch), ["01-rest.png", "02-recording.png"]);
  for (const md5 of Object.values(approved.appStoreWatch)) assert.match(md5, /^[0-9a-f]{32}$/);
});

test("every baros.fit screenshot and recording has an approved hash", () => {
  const screenshots = listing.shots.flatMap((shot) => shot.site ?? []);
  for (const asset of [...screenshots, listing.siteVideo.file, listing.siteVideo.poster, listing.siteWatch]) {
    assert.match(approvedAssets[`src/assets/${asset}`] ?? "", /^[0-9a-f]{64}$/, `${asset} has no approved hash`);
  }
});

test("the built homepage uses the screenshots, recording, poster and Watch screen from the release listing", async () => {
  const home = await read("SupportSite/dist/index.html");
  // Vercel caches these paths for a year, so each name must carry a hash of the file.
  const builtFile = async (html, attribute, source, extension) => {
    const name = source.replace(/\.[^.]+$/, "");
    const url = html.match(new RegExp(` ${attribute}="/(_astro/${name}\\.[\\w-]{8,}\\.${extension})"`))?.[1];
    assert.ok(url, `the homepage has no hashed ${attribute} for ${source}`);
    const file = new URL(`SupportSite/dist/${url}`, repo);
    await access(file);
    return file;
  };
  const screenshots = listing.shots.flatMap((shot) => shot.site ?? []);
  for (const image of [...screenshots, listing.siteWatch]) await builtFile(home, "src", image, "webp");

  const video = home.match(/<video\b[^>]*>/)?.[0] ?? "";
  await builtFile(video, "poster", listing.siteVideo.poster, "webp");
  const recording = await builtFile(video, "src", listing.siteVideo.file, "mp4");
  const sha256 = createHash("sha256").update(await readFile(recording)).digest("hex");
  assert.equal(sha256, approvedAssets[`src/assets/${listing.siteVideo.file}`], "the build changed the recording");
});
