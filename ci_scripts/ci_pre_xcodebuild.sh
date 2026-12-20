#!/bin/sh

set -eu

if [ "${CI_XCODEBUILD_ACTION:-}" != "archive" ]; then
  exit 0
fi

# Baros Dev archives the Debug configuration, which never uploads dSYMs.
if [ "${CI_XCODE_SCHEME:-}" = "Baros Dev" ]; then
  exit 0
fi

if command -v sentry-cli >/dev/null 2>&1; then
  exit 0
fi

brew trust --tap getsentry/tools
brew install getsentry/tools/sentry-cli@3
