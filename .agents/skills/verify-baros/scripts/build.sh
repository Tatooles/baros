#!/usr/bin/env bash
# Build the Debug Baros app for the iOS Simulator and record which source it came from.
# Usage: build.sh <derived-data-dir>
# Use an absolute path in your scratchpad, or <worktree>/DerivedData/baros-verify (git-ignored).
# stdout is only the .app path; the xcodebuild log goes to <derived-data-dir>/baros-verify-build.log.
# Debug is required: the --uitest-* launch arguments the verify-baros skill relies on are
# compiled out of Release.
set -euo pipefail
dd="${1:?usage: build.sh <derived-data-dir>}"
here="$(cd "$(dirname "$0")" && pwd)"
# Take a build slot first, so the source stamps below cover only this build and not the wait.
if [ -z "${BAROS_BUILD_SLOT_HELD:-}" ]; then
  exec "$here/../../../../scripts/build-slot.py" "$here/build.sh" "$dd"
fi
mkdir -p "$dd"
dd="$(cd "$dd" && pwd)"
repo="$(git -C "$here" rev-parse --show-toplevel)"
cd "$repo"
log="$dd/baros-verify-build.log"
stamp_before="$("$here/source-stamp.sh")"
# Drop the previous stamp first, so a failed or interrupted build never sits next to a stamp that matches.
rm -f "$dd/baros-verify-source.txt"
packages="$(scripts/shared-packages.py)"
# ARCHS: the ConvexMobile xcframework ships no x86_64 simulator slice, so a generic
# simulator build (both archs) fails to link. Build only the host's architecture.
if ! xcodebuild build -project Baros.xcodeproj -scheme Baros -configuration Debug \
  -clonedSourcePackagesDirPath "$packages" -disableAutomaticPackageResolution \
  -destination 'generic/platform=iOS Simulator' ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=YES \
  -derivedDataPath "$dd" -quiet $(scripts/compile-cache.py) >"$log" 2>&1; then
  tail -40 "$log" >&2
  echo "build failed; full log: $log" >&2
  exit 1
fi
app="$dd/Build/Products/Debug-iphonesimulator/Baros.app"
[ -d "$app" ] || { echo "build succeeded but $app is missing" >&2; exit 1; }
stamp_after="$("$here/source-stamp.sh")"
if [ "$stamp_before" != "$stamp_after" ]; then
  echo "source changed during the build ($stamp_before -> $stamp_after); rebuild" >&2
  exit 1
fi
echo "$stamp_after" >"$dd/baros-verify-source.txt"
echo "$app"
