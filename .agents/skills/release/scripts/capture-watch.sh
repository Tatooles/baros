#!/usr/bin/env bash
# Run after releasing the iPhone and booting the reserved 46 mm Watch.
set -euo pipefail
udid="${1:?usage: capture-watch.sh <booted-watch-udid> <raw-dir>}"
out="${2:?usage: capture-watch.sh <booted-watch-udid> <raw-dir>}"
root="$(git rev-parse --show-toplevel)"
derived="$root/.build/marketing-capture"
bundle="com.kevintatooles.LiftingLog.dev.watchkitapp"

mkdir -p "$out"
rm -f "$out/watch.png"
xcrun simctl list devices booted -j | node -e '
  const devices = Object.values(JSON.parse(require("fs").readFileSync(0, "utf8")).devices).flat();
  const watch = devices.find(d => d.udid === process.argv[1]);
  if (!watch?.deviceTypeIdentifier.includes("Apple-Watch-") || !watch.deviceTypeIdentifier.endsWith("-46mm")) {
    throw new Error("Boot the reserved 46 mm Apple Watch simulator first.");
  }
' "$udid"

"$root/scripts/build-slot.py" xcodebuild build -project "$root/Baros.xcodeproj" -scheme BarosWatch -configuration Debug \
  -destination 'generic/platform=watchOS Simulator' -derivedDataPath "$derived" \
  ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=YES -quiet
xcrun simctl install "$udid" "$derived/Build/Products/Debug-watchsimulator/BarosWatch.app"
tmp="$(mktemp -d "$out/.watch.XXXXXX")"
cleanup() {
  xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT
xcrun simctl launch --terminate-running-process "$udid" "$bundle" --uitest-watch-recording \
  --uitest-watch-rest -AppleLanguages '(en)' -AppleLocale en_US

# Wait for the actual workout screen, not a splash, permission sheet or the idle view.
for attempt in {1..10}; do
  xcrun simctl io "$udid" screenshot "$tmp/frame.png" >/dev/null
  if swift - "$tmp/frame.png" <<'SWIFT'
import Vision
let request = VNRecognizeTextRequest()
request.recognitionLevel = .fast
request.usesLanguageCorrection = false
try VNImageRequestHandler(url: URL(fileURLWithPath: CommandLine.arguments[1])).perform([request])
let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
exit(["Rest", "132", "BPM", "End"].allSatisfy(text.contains) ? 0 : 1)
SWIFT
  then
    mv "$tmp/frame.png" "$out/watch.png"
    echo "captured $out/watch.png"
    exit 0
  fi
done
echo "error: Watch workout with rest countdown and sample heart rate never appeared" >&2
exit 1
