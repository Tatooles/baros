#!/usr/bin/env bash
set -euo pipefail

udid="${1:?usage: capture-screens.sh <simulator-udid> <out-dir> <agent-device>}"
out="${2:?usage: capture-screens.sh <simulator-udid> <out-dir> <agent-device>}"
ad="${3:?pass the agentDevice.command bound to this simulator by device_open}"
[[ -x "$ad" ]] || { echo "error: invalid agent-device command: $ad" >&2; exit 1; }
if ! ffmpeg -hide_banner -encoders 2>/dev/null | grep -w libx264 >/dev/null; then
  echo "error: recording the site clip requires ffmpeg with libx264" >&2
  exit 1
fi
root="$(git rev-parse --show-toplevel)"
derived="$root/.build/marketing-capture"
result="$derived/MarketingCapture.xcresult"

name="$(xcrun simctl list devices -j | node -e '
  const udid = process.argv[1];
  const all = Object.values(JSON.parse(require("fs").readFileSync(0, "utf8")).devices).flat();
  process.stdout.write(all.find((d) => d.udid === udid)?.name ?? "");
' "$udid")"
[[ "$name" == *"iPhone 17 Pro"* ]] || {
  echo "error: $udid is '${name:-unknown}'; capture on the iPhone 17 Pro pool device" >&2
  exit 1
}

mkdir -p "$out"
# A new capture must not pick up an older Watch screen from this directory.
rm -f "$out/set.mp4" "$out/set.jpg" "$out/watch.png"
rm -rf "$result" "$derived/attachments"
trap 'xcrun simctl status_bar "$udid" clear || true' EXIT
xcrun simctl status_bar "$udid" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100

TEST_RUNNER_BAROS_MARKETING_CAPTURE=1 xcodebuild test \
  -project "$root/Baros.xcodeproj" -scheme Baros -configuration Debug \
  -destination "platform=iOS Simulator,id=$udid" \
  -derivedDataPath "$derived" -resultBundlePath "$result" \
  -only-testing:BarosUITests/MarketingScreenshotTests \
  -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1 \
  -quiet

xcrun xcresulttool export attachments --path "$result" --output-path "$derived/attachments" >/dev/null
node --input-type=module - "$derived/attachments" "$out" "$root/docs/release/listing.json" <<'EOF'
import { copyFileSync, readFileSync } from "node:fs";
const [dir, out, listingPath] = process.argv.slice(2);
const manifest = JSON.parse(readFileSync(`${dir}/manifest.json`, "utf8"));
const found = new Map();
for (const test of manifest) {
  for (const a of test.attachments ?? []) {
    const match = (a.suggestedHumanReadableName ?? "").match(/^marketing-([a-z-]+?)(_\d+)?(_[0-9A-F-]+)?\.png$/i);
    if (match) found.set(match[1], a.exportedFileName);
  }
}
const shots = JSON.parse(readFileSync(listingPath, "utf8")).shots.map((s) => s.id);
const missing = shots.filter((id) => !found.has(id));
for (const id of shots.filter((id) => found.has(id))) {
  copyFileSync(`${dir}/${found.get(id)}`, `${out}/${id}.png`);
  console.log(`captured ${out}/${id}.png`);
}
if (missing.length) {
  console.error(`missing captures: ${missing.join(", ")}`);
  process.exit(1);
}
EOF

"$(dirname "$0")/capture-set.sh" "$ad" "$out"
