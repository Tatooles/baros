#!/usr/bin/env bash
set -euo pipefail

next="${1:?usage: bump-version.sh <next-version>}"
[[ "$next" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo "error: '$next' is not a version like 1.6" >&2; exit 1; }

root="$(git rev-parse --show-toplevel)"
cd "$root"
catalog="BarosCore/Sources/BarosCore/App/AppReleaseCatalog.swift"
xcconfig="Config/Base.xcconfig"

current="$(sed -n -E 's/^MARKETING_VERSION = ([0-9.]+)$/\1/p' "$xcconfig")"
[[ -n "$current" ]] || { echo "error: MARKETING_VERSION not found in $xcconfig" >&2; exit 1; }
[[ "$current" != "$next" ]] || { echo "error: already at $next" >&2; exit 1; }

sed -i '' -E "s/^MARKETING_VERSION = ${current//./\\.}$/MARKETING_VERSION = ${next}/" "$xcconfig"

if ! grep -q "version: \"$next\"" "$catalog"; then
  last="$(grep -n 'AppReleaseDefinition(version: "' "$catalog" | tail -1 | cut -d: -f1)"
  indent="$(sed -n "${last}p" "$catalog" | sed -E 's/^([[:space:]]*).*/\1/')"
  sed -i '' "${last}a\\
${indent}AppReleaseDefinition(version: \"${next}\", whatsNewSheet: nil),
" "$catalog"
fi

# The version lives only in the xcconfig; a MARKETING_VERSION in the pbxproj would override it.
config_count="$(grep -c -E "^MARKETING_VERSION = ${next//./\\.}$" "$xcconfig" || true)"
pbx_count="$(grep -c "MARKETING_VERSION" Baros.xcodeproj/project.pbxproj || true)"
if [[ "$config_count" != 1 || "$pbx_count" != 0 ]]; then
  echo "error: bump incomplete ($xcconfig=$config_count, pbxproj MARKETING_VERSION entries=$pbx_count)" >&2
  exit 1
fi

echo "Bumped $current -> $next ($xcconfig, catalog)."
echo "Tests mentioning $current or the upgrade path (change only those asserting the current release):"
git grep -n -E "\"${current//./\\.}\"|Baros ${current//./\\.}|lastProcessedAppVersion|lastSeenWhatsNewVersion" -- BarosTests BarosUITests BarosCore/Tests || echo "  none"
