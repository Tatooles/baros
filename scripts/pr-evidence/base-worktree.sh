#!/usr/bin/env bash
# Check out the "before" side of a before/after comparison in its own worktree, leaving
# this checkout alone. The commit is the merge base of HEAD and <ref> (default origin/main),
# so commits that landed on main after the branch started don't show up as "before".
# Usage: base-worktree.sh <dir-in-scratchpad> [<ref>]
# Prints the worktree path last. Remove it afterwards with: git worktree remove --force <path>
set -euo pipefail
dir="${1:?usage: base-worktree.sh <dir-in-scratchpad> [<ref>]}"
ref="${2:-origin/main}"
repo="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
[ "$ref" = origin/main ] && git -C "$repo" fetch --quiet origin main 2>/dev/null || true
base="$(git -C "$repo" merge-base HEAD "$ref")"
if [ -e "$dir" ]; then
  have="$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)"
  [ "$have" = "$base" ] || { echo "$dir exists and is not a checkout of $base; pick a new dir" >&2; exit 1; }
else
  git -C "$repo" worktree add --quiet --detach "$dir" "$base" >&2
fi
echo "before: $(git -C "$dir" log -1 --format='%h %s' "$base")" >&2
cd "$dir" && pwd
