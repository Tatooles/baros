#!/usr/bin/env bash
# Upload PR screenshots and recordings to a secret gist, and print the Markdown to paste into
# the PR body, pinned to the gist commit.
# Usage: upload.sh <title> <file>...
# Gists are flat, so file names must be unique, such as before-<step>.png and after-<step>.png.
set -euo pipefail
title="${1:?usage: upload.sh <title> <file>...}"; shift
[ $# -gt 0 ] || { echo "no files to upload" >&2; exit 2; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
seen=" "
for f in "$@"; do
  [ -f "$f" ] || { echo "missing $f" >&2; exit 2; }
  name="$(basename -- "$f")"
  [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "rename $name: start with a letter or digit, then use only letters, digits, dots, dashes, and underscores" >&2; exit 2; }
  # macOS file names ignore case, so compare them lowercased.
  key="$(lower "$name")"
  [ "$key" != readme.md ] || { echo "rename $name: the gist uses README.md" >&2; exit 2; }
  case "$seen" in *" $key "*) echo "two files are named $name, ignoring case; gists are flat, so give them unique names such as before-$name" >&2; exit 2;; esac
  seen="$seen$key "
done
# Look up the owner before creating anything, so this failing can't leave a gist behind.
owner="$(gh api user -q .login)"
work="$(mktemp -d)"; id=""; uploaded=""
# On any failure after the gist exists, delete it rather than leave an empty secret gist behind.
trap 'rm -rf "$work"; [ -z "$id" ] || [ -n "$uploaded" ] || gh gist delete "$id" --yes >/dev/null 2>&1' EXIT
printf '# %s\n\nBaros PR evidence. See .github/pull_request_evidence.md in the repo.\n' "$title" >"$work/README.md"
# gh gist create takes text only, so binaries go in through the gist's git repo.
url="$(gh gist create --desc "$title" "$work/README.md")"  # secret unless --public
id="${url##*/}"
gh gist clone "$id" "$work/gist" -- --quiet
for f in "$@"; do cp -- "$f" "$work/gist/$(basename -- "$f")"; done
git -C "$work/gist" add -A
git -C "$work/gist" -c user.name=baros-pr-evidence -c user.email=baros-pr-evidence@users.noreply.github.com \
  commit --quiet -m "$title"
git -C "$work/gist" push --quiet origin HEAD
sha="$(git -C "$work/gist" rev-parse HEAD)"
uploaded=1
echo "gist: $url" >&2
for f in "$@"; do
  name="$(basename -- "$f")"; raw="https://gist.githubusercontent.com/$owner/$id/raw/$sha/$name"
  case "$(lower "$name")" in
    *.png|*.jpg|*.jpeg|*.gif) echo "<img src=\"$raw\" width=\"300\" alt=\"${name%.*}\">";;
    *) echo "[${name}]($raw)";;
  esac
done
