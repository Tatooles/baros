#!/bin/sh
# Build phase "Upload Debug Symbols to Sentry" (Baros target): uploads dSYMs from
# Release archives. Xcode Cloud installs sentry-cli in ci_scripts/ci_pre_xcodebuild.sh.
set -euo pipefail

# A normal Release build does not require upload credentials. Archives do.
if [ "${CONFIGURATION}" != "Release" ] || [ "${ACTION}" != "install" ]; then
  exit 0
fi

if [ -z "${SENTRY_AUTH_TOKEN:-}" ]; then
  echo "error: SENTRY_AUTH_TOKEN is required to upload archive dSYMs"
  exit 1
fi

if ! command -v sentry-cli >/dev/null 2>&1; then
  echo "error: sentry-cli is required to upload archive dSYMs"
  exit 1
fi

export SENTRY_ORG=kevin-tatooles
export SENTRY_PROJECT=baros-ios
sentry-cli debug-files upload "${DWARF_DSYM_FOLDER_PATH}"
