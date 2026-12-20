#!/bin/sh
# Build phase "Write Build Source Metadata" (Baros target): writes BuildSourceMetadata.plist
# into Debug app bundles and removes it from other configurations.
set -euo pipefail

metadata_path="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/BuildSourceMetadata.plist"

if [ "${CONFIGURATION}" != "Debug" ]; then
  rm -f "${metadata_path}"
  exit 0
fi

mkdir -p "$(dirname "${metadata_path}")"

branch="Unknown"
short_commit=""
has_local_changes="NO"

if /usr/bin/git -C "${SRCROOT}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  branch="$(/usr/bin/git -C "${SRCROOT}" symbolic-ref --short HEAD 2>/dev/null || true)"
  if [ -z "${branch}" ]; then
    branch="Detached HEAD"
  fi

  short_commit="$(/usr/bin/git -C "${SRCROOT}" rev-parse --short HEAD 2>/dev/null || true)"

  if ! /usr/bin/git -C "${SRCROOT}" diff --quiet --ignore-submodules -- 2>/dev/null; then
    has_local_changes="YES"
  fi
  if ! /usr/bin/git -C "${SRCROOT}" diff --cached --quiet --ignore-submodules -- 2>/dev/null; then
    has_local_changes="YES"
  fi
  if [ -n "$(/usr/bin/git -C "${SRCROOT}" ls-files --others --exclude-standard 2>/dev/null)" ]; then
    has_local_changes="YES"
  fi
fi

# Xcode Cloud checks out a detached merge commit. Name the pull
# request and its commit instead when Xcode Cloud provides them.
if [ -n "${CI_PULL_REQUEST_NUMBER:-}" ]; then
  branch="${CI_PULL_REQUEST_SOURCE_BRANCH:-Unknown} (PR #${CI_PULL_REQUEST_NUMBER})"
elif [ -n "${CI_BRANCH:-}" ]; then
  branch="${CI_BRANCH}"
fi
if [ -n "${CI_COMMIT:-}" ]; then
  short_commit="$(printf '%s' "${CI_COMMIT}" | cut -c1-7)"
fi

rm -f "${metadata_path}"
/usr/bin/plutil -create xml1 "${metadata_path}"
/usr/bin/plutil -insert Branch -string "${branch}" "${metadata_path}"
/usr/bin/plutil -insert ShortCommit -string "${short_commit}" "${metadata_path}"
/usr/bin/plutil -insert HasLocalChanges -bool "${has_local_changes}" "${metadata_path}"
/usr/bin/plutil -insert BuiltAt -string "$(/bin/date '+%Y-%m-%d %H:%M:%S %z')" "${metadata_path}"
/usr/bin/plutil -insert Configuration -string "${CONFIGURATION}" "${metadata_path}"
