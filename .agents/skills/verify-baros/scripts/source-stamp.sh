#!/usr/bin/env bash
# Print a stamp of the app's source: HEAD plus a hash of uncommitted changes to app code.
# build.sh saves it beside the build; doctor.sh compares it to the current checkout.
set -euo pipefail
repo="$(git -C "$(cd "$(dirname "$0")" && pwd)" rev-parse --show-toplevel)"
cd "$repo"
paths=(Baros BarosCore/Sources BarosCore/Package.swift BarosLiveActivity project.yml Baros.xcodeproj)
dirty="$( {
  git diff --binary HEAD -- "${paths[@]}"
  git ls-files -z --others --exclude-standard -- "${paths[@]}" |
    while IFS= read -r -d '' f; do shasum -- "$f"; done
} | shasum | cut -c1-12)"
echo "$(git rev-parse --short HEAD) $dirty"
