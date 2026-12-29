import assert from "node:assert/strict";
import { test } from "node:test";
import { APP_BUNDLE_ID, BUNDLE_IDS, exportOptions, profilesNamed, usableProfile } from "./phone-build.mjs";

const profile = (id, profileState, certificateId) => ({
  id,
  attributes: { profileState },
  relationships: { certificates: { data: [{ type: "certificates", id: certificateId }] } },
});

test("a profile is reused only while it is active and holds the signing certificate", () => {
  const invalid = profile("invalid", "INVALID", "current");
  const old = profile("old", "ACTIVE", "revoked");
  const good = profile("good", "ACTIVE", "current");

  assert.equal(usableProfile([invalid, old, good], "current"), good);
  assert.equal(usableProfile([invalid, old], "current"), null);
  assert.equal(usableProfile([], "current"), null);
});

test("the app's profile is never confused with its extensions'", () => {
  const found = ["app.watchkitapp", "app", "app.LiveActivity"].map((name) => ({ attributes: { name } }));

  assert.deepEqual(profilesNamed(found, "app"), [found[1]]);
  assert.deepEqual(profilesNamed(found, "missing"), []);
});

test("builds are signed for the dev app only and can never go to the App Store", () => {
  assert.equal(APP_BUNDLE_ID, "com.kevintatooles.LiftingLog.dev");
  assert.ok(BUNDLE_IDS.every((id) => id === APP_BUNDLE_ID || id.startsWith(`${APP_BUNDLE_ID}.`)));

  const plist = exportOptions({ [APP_BUNDLE_ID]: "Example profile" });
  assert.match(plist, /<key>testFlightInternalTestingOnly<\/key><true\/>/);
  assert.match(plist, /<key>com\.kevintatooles\.LiftingLog\.dev<\/key><string>Example profile<\/string>/);
});
