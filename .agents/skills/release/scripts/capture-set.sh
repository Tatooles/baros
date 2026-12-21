#!/usr/bin/env bash
# Use the Debug app installed by MarketingScreenshotTests on the same pool device.
set -euo pipefail
ad="${1:?pass the agentDevice.command from device_open}"
out="${2:?pass the raw listing directory}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
tmp="$(mktemp -d "$out/.recording.XXXXXX")"
recording=false
cleanup() {
  if $recording; then "$ad" record stop || true; fi
  rm -rf "$tmp"
}
trap cleanup EXIT
rm -f "$out/set.mp4" "$out/set.jpg"

"$ad" open com.kevintatooles.LiftingLog.dev --relaunch \
  --launch-args=--uitest-in-memory-store --launch-args=--uitest-force-signed-out-auth \
  --launch-args=--uitest-skip-first-run-experience --launch-args=--uitest-reset-app-appearance \
  --launch-args=--uitest-reset-home-ring-period --launch-args=--uitest-reset-signed-out-reminder \
  --launch-args=--uitest-seed-marketing --launch-args=--uitest-marketing-capture \
  --launch-args=--uitest-heart-rate --launch-args=132 \
  --launch-args=-Baros.AppleHealth.saveWorkouts --launch-args=NO \
  --launch-args=-AppleLanguages '--launch-args=(en)' --launch-args=-AppleLocale --launch-args=en_US

press() {
  "$ad" wait "$1" 8000
  "$ad" press "$1"
}
"$ad" wait id=HomeTitle 15000
press id=StartWorkoutButton
# The next controls are visible to accessibility before iOS finishes moving the sheet.
"$ad" wait stable 650 5000
press id=UseTemplateButton
"$ad" wait stable 650 5000
press 'id="TemplateRow-Push Day"'
"$ad" wait stable 650 5000
press id=StartFromTemplateButton
"$ad" wait id=WorkoutTitle 8000
# A live workout clock never settles. Allow the presentation animation to finish.
"$ad" wait 800
press id=SetCompletionButton-0-0
"$ad" wait 'id=SetCompletionButton-0-0 label="Mark set incomplete"' 5000
press id=SetCompletionButton-0-1
"$ad" wait 'id=SetCompletionButton-0-1 label="Mark set incomplete"' 5000
press id=SkipRestButton
"$ad" wait absent 'label="Rest timer"' 5000

# T3 may save the recording and its gesture sidecar in the working directory.
cd "$tmp"
"$ad" wait 'id=SetRepsField-0-2 value="Suggested 5"' 5000
"$ad" record start --scope device "$tmp/workout.mp4" --hide-touches
recording=true
# An empty field announces its suggestion as its accessibility value.
# Enter a digit only in a fresh, focused field and verify carry-forward.
"$ad" press id=SetRepsField-0-2
"$ad" wait 'id=SetRepsField-0-2 focused=true value="Suggested 5"' 5000
"$ad" type 6
"$ad" wait 'id=SetRepsField-0-2 value=6' 5000
"$ad" wait 'id=SetRepsField-0-3 value="Suggested 6"' 5000
"$ad" press id=SetCompletionButton-0-2
"$ad" wait 'id=SetCompletionButton-0-2 label="Mark set incomplete"' 5000
"$ad" wait 'label="Rest timer"' 5000
# Keep the timer visible for the first tick.
sleep 1.5
"$ad" record stop
recording=false

# Keep the full screen so the site can frame it responsively. Strip audio and metadata.
ffmpeg -nostdin -loglevel error -i "$tmp/workout.mp4" -an -map_metadata -1 \
  -vf 'fps=24,scale=804:-2:flags=lanczos' -c:v libx264 -crf 18 -pix_fmt yuv420p \
  -movflags +faststart "$tmp/set.mp4"
ffmpeg -nostdin -loglevel error -i "$tmp/set.mp4" -frames:v 1 -q:v 2 "$tmp/set.jpg"
mv "$tmp/set.jpg" "$tmp/set.mp4" "$out/"
echo "captured $out/set.mp4"
