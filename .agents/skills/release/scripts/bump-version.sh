#!/usr/bin/env bash
set -euo pipefail

next="${1:?usage: bump-version.sh <next-version>}"
[[ "$next" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo "error: '$next' is not a version like 1.6" >&2; exit 1; }

root="$(git rev-parse --show-toplevel)"
cd "$root"
pbxproj="Baros.xcodeproj/project.pbxproj"

current="$(sed -n -E 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*([0-9.]+).*/\1/p' project.yml)"
[[ -n "$current" ]] || { echo "error: MARKETING_VERSION not found in project.yml" >&2; exit 1; }
[[ "$current" != "$next" ]] || { echo "error: already at $next" >&2; exit 1; }

sed -i '' -E "s/^([[:space:]]*MARKETING_VERSION:[[:space:]]*)${current//./\\.}$/\1${next}/" project.yml
sed -i '' -E "s/MARKETING_VERSION = ${current//./\\.};/MARKETING_VERSION = ${next};/" "$pbxproj"

yml_count="$(grep -c -E "^[[:space:]]*MARKETING_VERSION:[[:space:]]*${next//./\\.}$" project.yml || true)"
pbx_count="$(grep -c "MARKETING_VERSION = ${next};" "$pbxproj" || true)"
stale_count="$(grep -c "MARKETING_VERSION = ${current};" "$pbxproj" || true)"
if [[ "$yml_count" != 1 || "$pbx_count" -lt 1 || "$stale_count" != 0 ]]; then
  echo "error: bump incomplete (project.yml=$yml_count, pbxproj=$pbx_count, stale pbxproj=$stale_count)" >&2
  exit 1
fi

echo "Bumped $current -> $next (project.yml, $pbx_count pbxproj entries)."
echo "Tests mentioning $current or the upgrade path (change only those asserting the current release):"
git grep -n -E "\"${current//./\\.}\"|Baros ${current//./\\.}|lastProcessedAppVersion|lastSeenWhatsNewVersion" -- BarosTests BarosUITests BarosCore/Tests || echo "  none"
