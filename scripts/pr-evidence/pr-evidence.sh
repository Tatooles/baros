#!/usr/bin/env bash
# Host PR evidence in a secret gist, and check that a PR's images render.
#
#   pr-evidence.sh upload <title> <file>...   create a secret gist holding the files and print
#                                             Markdown for each, pinned to the gist commit
#   pr-evidence.sh check <pr-number>          fetch the PR as GitHub renders it and confirm every
#                                             image in the body loads; exit code is the failure count
#
# Gists are flat, so files with the same name in different folders collide: name them
# before-<step>.png / after-<step>.png first. Images and GIFs render inline from a gist; an MP4
# shows as a link, so pair it with a GIF from prepare-video.sh.
set -euo pipefail
cmd="${1:-}"; shift || true
case "$cmd" in
upload)
  title="${1:?usage: pr-evidence.sh upload <title> <file>...}"; shift
  [ $# -gt 0 ] || { echo "no files to upload" >&2; exit 2; }
  for f in "$@"; do
    [ -f "$f" ] || { echo "missing $f" >&2; exit 2; }
    [ "$(stat -f %z "$f")" -lt 10000000 ] || { echo "$f is over 10 MB; run prepare-video.sh or crop it" >&2; exit 2; }
  done
  work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
  printf '# %s\n\nBaros PR evidence. See .github/pull_request_evidence.md in the repo.\n' "$title" >"$work/README.md"
  # gh gist create takes text only; binaries go in through the gist's git repo.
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
  ;;
check)
  pr="${1:?usage: pr-evidence.sh check <pr-number>}"
  # body_html is the body after GitHub's Markdown renderer, so a broken tag or table drops its images.
  html="$(gh api "repos/{owner}/{repo}/pulls/$pr" -H 'Accept: application/vnd.github.html+json' -q .body_html)"
  srcs="$(grep -oE '<img [^>]*src="[^"]+"' <<<"$html" | sed -E 's/.*src="([^"]+)"/\1/' || true)"
  [ -n "$srcs" ] || { echo "FAIL  PR #$pr has no rendered images"; exit 1; }
  fails=0
  while IFS= read -r src; do
    type="$(curl -sL -o /dev/null -w '%{http_code} %{content_type}' "$src")"
    case "$type" in
      "200 image/"*) echo "ok    $type ${src:0:90}";;
      *) echo "FAIL  $type ${src:0:90}"; fails=$((fails + 1));;
    esac
  done <<<"$srcs"
  exit "$fails"
  ;;
*) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 2;;
esac
