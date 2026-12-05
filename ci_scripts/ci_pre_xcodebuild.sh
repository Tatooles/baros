#!/bin/sh

set -eu

if [ "${CI_XCODEBUILD_ACTION:-}" != "archive" ]; then
  exit 0
fi

if command -v sentry-cli >/dev/null 2>&1; then
  exit 0
fi

# Homebrew refuses getsentry/tools until it's trusted, and that tap's sentry-cli now
# installs the 4.x `sentry` binary, so this installs a pinned sentry-cli directly.
version="3.8.3"
sha256="c3644246e3d1dd8115921ecf439168d486b5fd945f3f0f44377288936fb13fa6"
download="$(mktemp)"
curl -fsSL --retry 3 -o "$download" "https://downloads.sentry-cdn.com/sentry-cli/${version}/sentry-cli-Darwin-universal"
echo "${sha256}  ${download}" | shasum -a 256 -c -
# The archive's dSYM upload phase finds Homebrew's bin on its PATH.
install -m 0755 "$download" "$(brew --prefix)/bin/sentry-cli"
sentry-cli --version
