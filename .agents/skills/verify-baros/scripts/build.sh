#!/usr/bin/env bash
# Build the Debug Baros app for the iOS Simulator and record which source it came from.
# Usage: build.sh <derived-data-dir>
# Prints the .app path on its last line. Debug is required: the --uitest-* launch
# arguments the verify-baros skill relies on are compiled out of Release.
set -euo pipefail
dd="${1:?usage: build.sh <derived-data-dir> (your scratchpad or agent worktree, never the repo)}"
repo="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
cd "$repo"
mkdir -p "$dd"
log="$dd/baros-verify-build.log"
# ARCHS: the ConvexMobile xcframework ships no x86_64 simulator slice, so a generic
# simulator build (both archs) fails to link. Build only the host's architecture.
if ! xcodebuild build -project Baros.xcodeproj -scheme Baros -configuration Debug \
  -destination 'generic/platform=iOS Simulator' ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=YES \
  -derivedDataPath "$dd" -quiet >"$log" 2>&1; then
  tail -40 "$log" >&2
  echo "build failed; full log: $log" >&2
  exit 1
fi
app="$dd/Build/Products/Debug-iphonesimulator/Baros.app"
[ -d "$app" ] || { echo "build succeeded but $app is missing" >&2; exit 1; }
"$(dirname "$0")/source-stamp.sh" >"$dd/baros-verify-source.txt"
echo "$app"
