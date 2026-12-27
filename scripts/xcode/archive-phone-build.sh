#!/bin/bash
# Archives the dev app (Debug, com.kevintatooles.LiftingLog.dev) for a pull request's TestFlight
# build. It needs no Apple account: the archive gets ad hoc signatures that carry the entitlements,
# and .github/workflows/phone-build.yml replaces them with real ones.
#
#   scripts/xcode/archive-phone-build.sh <build-number> <output-directory> [xcodebuild arguments]
set -euo pipefail

build_number="${1:?build number}"
output="${2:?output directory}"
shift 2

cd "$(dirname "$0")/../.."
archive="${output}/Baros.xcarchive"
app="${archive}/Products/Applications/Baros.app"
mkdir -p "${output}"
rm -rf "${archive}"

# Xcode won't sign HealthKit without a provisioning profile, so it builds unsigned.
xcodebuild archive \
  -project Baros.xcodeproj \
  -scheme Baros \
  -configuration Debug \
  -destination generic/platform=iOS \
  -archivePath "${archive}" \
  -disableAutomaticPackageResolution \
  "$@" \
  CODE_SIGNING_ALLOWED=NO \
  COMPILER_INDEX_STORE_ENABLE=NO \
  CURRENT_PROJECT_VERSION="${build_number}"

# Exporting copies entitlements from the archive's signatures, so sign with them, inside out.
domain="$(sed -n 's/^CLERK_ASSOCIATED_DOMAIN = //p' Config/Baros.Debug.xcconfig)"
entitlements="${output}/Baros.entitlements"
sed "s|\$(CLERK_ASSOCIATED_DOMAIN)|${domain:?missing from Baros.Debug.xcconfig}|" Baros/Baros.entitlements > "${entitlements}"
if grep -F '$(' "${entitlements}" BarosWatch/BarosWatch.entitlements; then
  echo "error: archive-phone-build.sh doesn't expand the build setting above" >&2
  exit 1
fi

for framework in "${app}"/Frameworks/*; do
  codesign --force --sign - "${framework}"
done
codesign --force --sign - "${app}/PlugIns/BarosLiveActivity.appex"
codesign --force --sign - --entitlements BarosWatch/BarosWatch.entitlements "${app}/Watch/BarosWatch.app"
codesign --force --sign - --entitlements "${entitlements}" "${app}"
codesign --verify --deep --strict "${app}"

rm -rf "${archive}/dSYMs"
tar -czf "${output}/Baros.xcarchive.tar.gz" -C "${output}" Baros.xcarchive
