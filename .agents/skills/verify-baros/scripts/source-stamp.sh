#!/usr/bin/env bash
# Print a stamp of the app's source: HEAD plus a hash of uncommitted changes to app code.
# build.sh saves it beside the build; doctor.sh compares it to the current checkout.
set -euo pipefail
repo="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
cd "$repo"
paths=(Baros BarosCore/Sources BarosLiveActivity project.yml Baros.xcodeproj)
dirty="$( { git diff HEAD -- "${paths[@]}"; git ls-files --others --exclude-standard -- "${paths[@]}" | xargs -I{} shasum {}; } | shasum | cut -c1-12)"
echo "$(git rev-parse --short HEAD) $dirty"
