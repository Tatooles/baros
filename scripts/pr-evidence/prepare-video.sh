#!/usr/bin/env bash
# Make a screen recording fit a GitHub PR: an MP4 and a GIF, each under 9 MB to clear the 10 MB upload limit.
# Uses avconvert (ships with macOS) to re-encode and video-to-gif.swift (AVFoundation + ImageIO)
# for the GIF, so it needs no ffmpeg.
# Usage: prepare-video.sh <recording.mp4>
# Writes <name>-pr.mp4 and <name>.gif beside the input and prints both with their sizes.
set -euo pipefail
in="${1:?usage: prepare-video.sh <recording.mp4>}"
here="$(cd "$(dirname "$0")" && pwd)"
limit=$((9 * 1000 * 1000))  # under GitHub's 10 MB with room for its own rounding
base="${in%.*}"
size() { stat -f %z "$1"; }

# MP4: keep the original if it fits, otherwise step down avconvert presets until it does.
if [ "$(size "$in")" -lt "$limit" ]; then
  cp "$in" "$base-pr.mp4"
else
  for preset in Preset1280x720 Preset960x540 Preset640x480; do
    avconvert --preset "$preset" --source "$in" --output "$base-pr.mp4" --replace >/dev/null 2>&1
    [ "$(size "$base-pr.mp4")" -lt "$limit" ] && break
  done
fi

# GIF: halve the frame rate, then the width, until it fits.
fps=5; width=360
while :; do
  swift "$here/video-to-gif.swift" "$in" "$base.gif" "$fps" "$width" >/dev/null
  [ "$(size "$base.gif")" -lt "$limit" ] && break
  if [ "$fps" -gt 2 ]; then fps=$((fps / 2)); elif [ "$width" -gt 180 ]; then width=$((width / 2)); else break; fi
done

fail=0
for f in "$base-pr.mp4" "$base.gif"; do
  bytes="$(size "$f")"
  if [ "$bytes" -lt "$limit" ]; then echo "ok    $f $((bytes / 1000)) KB"
  else echo "FAIL  $f $((bytes / 1000)) KB is over 9 MB; record a shorter clip"; fail=1; fi
done
exit "$fail"
