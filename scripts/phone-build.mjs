#!/usr/bin/env node
// App Store Connect steps for pull requests' TestFlight builds (.github/workflows/phone-build.yml).
//
//   node scripts/phone-build.mjs export-options <directory>
//     Saves an App Store profile for each bundle in the dev app, creating any that are missing or no
//     longer valid, and writes the ExportOptions.plist that signs with them.
//   node scripts/phone-build.mjs publish <build-number> <notes-file>
//     Waits until TestFlight can install the build, then sets its "What to Test" notes.
//
// Needs ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH. export-options also needs CERTIFICATE_SERIAL.

import { createSign } from "node:crypto";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { pathToFileURL } from "node:url";

export const TEAM_ID = "RJGJJ38RV9";
export const APP_BUNDLE_ID = "com.kevintatooles.LiftingLog.dev";
export const BUNDLE_IDS = [APP_BUNDLE_ID, `${APP_BUNDLE_ID}.LiveActivity`, `${APP_BUNDLE_ID}.watchkitapp`];
const API = "https://api.appstoreconnect.apple.com";
const POLL_MS = 20_000;
const PROCESSING_LIMIT_MS = 40 * 60_000;

function token() {
  const encode = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
  const now = Math.floor(Date.now() / 1000);
  const input = [
    encode({ alg: "ES256", kid: process.env.ASC_KEY_ID, typ: "JWT" }),
    encode({ iss: process.env.ASC_ISSUER_ID, iat: now, exp: now + 600, aud: "appstoreconnect-v1" }),
  ].join(".");
  const signature = createSign("SHA256")
    .update(input)
    .sign({ key: readFileSync(process.env.ASC_KEY_PATH), dsaEncoding: "ieee-p1363" })
    .toString("base64url");
  return `${input}.${signature}`;
}

async function api(method, path, body) {
  const response = await fetch(API + path, {
    method,
    headers: { Authorization: `Bearer ${token()}`, "Content-Type": "application/json" },
    body: body && JSON.stringify(body),
  });
  if (response.status === 204) return null;
  const json = await response.json().catch(() => ({}));
  if (!response.ok) {
    const detail = (json.errors ?? []).map((error) => `${error.code}: ${error.detail}`).join("\n  ");
    throw new Error(`${method} ${path} returned HTTP ${response.status}\n  ${detail}`);
  }
  return json;
}

// openssl and Apple write the same serial with different case and leading zeros.
const normalizeSerial = (serial) => serial.toUpperCase().replace(/^0+/, "");

const profileName = (bundleId) => `PR builds ${bundleId}`;

/** Apple's name filter also returns longer names, and the app's name starts its extensions' names. */
export function profilesNamed(profiles, name) {
  return profiles.filter(({ attributes }) => attributes.name === name);
}

/** The profile to sign with, or null when it's missing, invalid, or made for another certificate. */
export function usableProfile(profiles, certificateId) {
  return (
    profiles.find(
      ({ attributes, relationships }) =>
        attributes.profileState === "ACTIVE" &&
        relationships.certificates.data.some(({ id }) => id === certificateId),
    ) ?? null
  );
}

export function exportOptions(profileNames) {
  const profiles = Object.entries(profileNames)
    .map(([bundleId, name]) => `    <key>${bundleId}</key><string>${name}</string>`)
    .join("\n");
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>${TEAM_ID}</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Apple Distribution</string>
  <key>provisioningProfiles</key>
  <dict>
${profiles}
  </dict>
  <key>testFlightInternalTestingOnly</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>uploadSymbols</key><false/>
</dict>
</plist>
`;
}

async function saveExportOptions(directory) {
  const serial = normalizeSerial(process.env.CERTIFICATE_SERIAL);
  const { data: certificates } = await api("GET", "/v1/certificates?limit=200");
  const certificate = certificates.find(({ attributes }) => normalizeSerial(attributes.serialNumber) === serial);
  if (!certificate) throw new Error("The signing certificate isn't in the Apple account. It may have been revoked.");

  const { data: bundleIds } = await api("GET", "/v1/bundleIds?limit=200");
  mkdirSync(directory, { recursive: true });
  const names = {};
  for (const identifier of BUNDLE_IDS) {
    const bundleId = bundleIds.find(({ attributes }) => attributes.identifier === identifier);
    if (!bundleId) throw new Error(`${identifier} isn't registered in the Apple account.`);
    const name = profileName(identifier);
    const { data: found } = await api(
      "GET",
      `/v1/profiles?filter[name]=${encodeURIComponent(name)}&include=certificates`,
    );
    const existing = profilesNamed(found, name);
    let profile = usableProfile(existing, certificate.id);
    if (!profile) {
      for (const { id } of existing) await api("DELETE", `/v1/profiles/${id}`);
      ({ data: profile } = await api("POST", "/v1/profiles", {
        data: {
          type: "profiles",
          attributes: { name, profileType: "IOS_APP_STORE" },
          relationships: {
            bundleId: { data: { type: "bundleIds", id: bundleId.id } },
            certificates: { data: [{ type: "certificates", id: certificate.id }] },
          },
        },
      }));
    }
    const { uuid, profileContent } = profile.attributes;
    writeFileSync(join(directory, `${uuid}.mobileprovision`), Buffer.from(profileContent, "base64"));
    names[identifier] = name;
  }
  writeFileSync(join(directory, "ExportOptions.plist"), exportOptions(names));
}

async function publish(buildNumber, notesFile) {
  const { data: apps } = await api("GET", `/v1/apps?filter[bundleId]=${APP_BUNDLE_ID}`);
  const deadline = Date.now() + PROCESSING_LIMIT_MS;
  let build;
  for (;;) {
    const { data } = await api("GET", `/v1/builds?filter[app]=${apps[0].id}&filter[version]=${buildNumber}`);
    build = data[0];
    const state = build?.attributes.processingState ?? "not listed yet";
    console.log(`Build ${buildNumber}: ${state}`);
    if (state === "VALID") break;
    if (state === "FAILED" || state === "INVALID") throw new Error(`Apple rejected build ${buildNumber}.`);
    if (Date.now() > deadline) throw new Error(`Build ${buildNumber} is still processing.`);
    await sleep(POLL_MS);
  }

  const whatsNew = readFileSync(notesFile, "utf8").trim();
  const { data: notes } = await api("GET", `/v1/builds/${build.id}/betaBuildLocalizations`);
  const english = notes.find(({ attributes }) => attributes.locale === "en-US");
  if (english) {
    await api("PATCH", `/v1/betaBuildLocalizations/${english.id}`, {
      data: { type: "betaBuildLocalizations", id: english.id, attributes: { whatsNew } },
    });
  } else {
    await api("POST", "/v1/betaBuildLocalizations", {
      data: {
        type: "betaBuildLocalizations",
        attributes: { locale: "en-US", whatsNew },
        relationships: { build: { data: { type: "builds", id: build.id } } },
      },
    });
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [command, ...args] = process.argv.slice(2);
  const commands = { "export-options": saveExportOptions, publish };
  if (!commands[command]) {
    console.error("usage: phone-build.mjs export-options <directory> | publish <build-number> <notes-file>");
    process.exit(2);
  }
  await commands[command](...args);
}
