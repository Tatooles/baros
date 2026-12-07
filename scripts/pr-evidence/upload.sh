#!/usr/bin/env bash
# Upload PR screenshots and recordings to a secret gist, and print the Markdown to paste into
# the PR body, pinned to the gist commit.
# Usage: upload.sh <title> <file>...
# Gists are flat, so give files unique names first, such as before-<step>.png and after-<step>.png.
set -euo pipefail
title="${1:?usage: upload.sh <title> <file>...}"; shift
[ $# -gt 0 ] || { echo "no files to upload" >&2; exit 2; }
for f in "$@"; do [ -f "$f" ] || { echo "missing $f" >&2; exit 2; }; done
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
printf '# %s\n\nBaros PR evidence. See .github/pull_request_evidence.md in the repo.\n' "$title" >"$work/README.md"
# gh gist create takes text only, so binaries go in through the gist's git repo.
url="$(gh gist create --desc "$title" "$work/README.md")"  # secret unless --public
id="${url##*/}"
gh gist clone "$id" "$work/gist" -- --quiet
for f in "$@"; do cp "$f" "$work/gist/$(basename "$f")"; done
git -C "$work/gist" add -A
git -C "$work/gist" -c user.name=baros-pr-evidence -c user.email=baros-pr-evidence@users.noreply.github.com \
  commit --quiet -m "$title"
git -C "$work/gist" push --quiet origin HEAD
sha="$(git -C "$work/gist" rev-parse HEAD)"
owner="$(gh api user -q .login)"
echo "gist: $url" >&2
for f in "$@"; do
  name="$(basename "$f")"; raw="https://gist.githubusercontent.com/$owner/$id/raw/$sha/$name"
  case "$name" in
    *.png|*.jpg|*.jpeg|*.gif) echo "<img src=\"$raw\" width=\"300\" alt=\"${name%.*}\">";;
    *) echo "[${name}]($raw)";;
  esac
done
