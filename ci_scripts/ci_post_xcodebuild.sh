#!/bin/sh

# Labels each Baros Dev TestFlight build with the pull request it came from, so
# the right build is easy to pick from TestFlight's build list. Production
# archives use another scheme and keep their notes unchanged.

set -eu

if [ "${CI_XCODE_SCHEME:-}" != "Baros Dev" ] || [ ! -d "${CI_APP_STORE_SIGNED_APP_PATH:-}" ]; then
  exit 0
fi

# TestFlight reads WhatToTest files from a TestFlight folder beside the project.
notes_dir="${CI_PRIMARY_REPOSITORY_PATH}/TestFlight"
mkdir -p "${notes_dir}"

commit="${CI_COMMIT:-}"
short_commit="$(printf '%s' "${commit}" | cut -c1-7)"
subject=""
if [ -n "${commit}" ]; then
  subject="$(git -C "${CI_PRIMARY_REPOSITORY_PATH}" log -1 --format=%s "${commit}" 2>/dev/null || true)"
fi

{
  if [ -n "${CI_PULL_REQUEST_NUMBER:-}" ]; then
    printf 'PR #%s - %s\n' "${CI_PULL_REQUEST_NUMBER}" "${CI_PULL_REQUEST_SOURCE_BRANCH:-}"
  else
    printf 'Branch %s\n' "${CI_BRANCH:-unknown}"
  fi
  printf 'Commit %s\n' "${short_commit}"
  if [ -n "${subject}" ]; then
    printf '%s\n' "${subject}"
  fi
  if [ -n "${CI_PULL_REQUEST_HTML_URL:-}" ]; then
    printf '%s\n' "${CI_PULL_REQUEST_HTML_URL}"
  fi
} | head -c 900 > "${notes_dir}/WhatToTest.en-US.txt"
