#!/usr/bin/env bash
# Print a stamp of the app's source: HEAD plus a hash of uncommitted changes to app code.
# build.sh saves it beside the build; doctor.sh compares it to the current checkout.
# Each git read runs as its own top-level command, so set -e and pipefail catch a failure
# (macOS bash 3.2 has no inherit_errexit for command substitutions).
set -euo pipefail
repo="$(git -C "$(cd "$(dirname "$0")" && pwd)" rev-parse --show-toplevel)"
cd "$repo"
paths=(Baros BarosCore/Sources BarosCore/Package.swift BarosLiveActivity Config scripts/xcode Baros.xcodeproj)
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
git diff --binary HEAD -- "${paths[@]}" >"$tmp"
git ls-files -z --others --exclude-standard -- "${paths[@]}" | xargs -0 shasum -- >>"$tmp"
head="$(git rev-parse --short HEAD)"
dirty="$(shasum <"$tmp" | cut -c1-12)"
echo "$head $dirty"
