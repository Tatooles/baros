#!/usr/bin/env bash
# Read-only: is this simulator + build worth driving? Changes nothing, including lease state.
# Run it after installing the build (SKILL.md -> Launch step 3) and before driving.
# Usage: doctor.sh <simulator-udid> <path-to-Baros.app>
# Exit 0 when every check passes; each failing check prints FAIL with what to do.
set -uo pipefail
udid="$(printf '%s' "${1:?usage: doctor.sh <simulator-udid> <path-to-Baros.app>}" | tr a-f A-F)"
app="${2:?usage: doctor.sh <simulator-udid> <path-to-Baros.app>}"
here="$(cd "$(dirname "$0")" && pwd)"
bundle=com.kevintatooles.LiftingLog.dev
fails=0
ok()   { echo "ok    $*"; }
fail() { echo "FAIL  $*"; fails=$((fails + 1)); }

pool="$HOME/.claude/simulator-pool.json"
if [ -f "$pool" ]; then
  grep -q "\"$udid\"" "$pool" && ok "simulator $udid is in the shared pool" \
    || fail "simulator $udid is not in $pool; pick a pool device, never a new one"
fi

state="$(xcrun simctl list devices -j | python3 -c '
import json, sys
u = sys.argv[1]
for runtime, devs in json.load(sys.stdin)["devices"].items():
    for d in devs:
        if d["udid"] == u:
            print(d["state"], d["name"], runtime.rsplit(".", 1)[-1], sep="|")
' "$udid")"
IFS='|' read -r sim_state sim_name sim_runtime <<<"$state"
if [ -z "$state" ]; then
  fail "no simulator with udid $udid"
elif [[ "$sim_runtime" != iOS-* ]]; then
  fail "$sim_name runs $sim_runtime; Baros needs an iOS pool device"
elif [ "$sim_state" = Booted ]; then
  ok "simulator booted: $sim_name ($sim_runtime)"
else
  fail "$sim_name is $sim_state; open it with device_open"
fi

# Raw guard state, read without running the guard (its `status` command reaps idle leases).
lease_file="$HOME/.claude/simulator-pool-state.json"
if [ -f "$lease_file" ]; then
  python3 -c '
import json, sys
lease = json.load(open(sys.argv[1])).get("leases", {}).get(sys.argv[2])
print("info  lease " + (json.dumps(lease) if lease else "none recorded; the storage hook reserves it on your first simulator call"))
' "$lease_file" "$udid"
fi

if [ -d "$app" ]; then
  case "$app" in
    */Debug-iphonesimulator/*) ok "build is Debug for the simulator: $app";;
    *) fail "$app is not a Debug-iphonesimulator build; the --uitest-* flags only exist in Debug";;
  esac
  built_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist" 2>/dev/null)"
  [ "$built_id" = "$bundle" ] && ok "bundle id $bundle" || fail "bundle id is '$built_id', expected $bundle"
  stamp_file="$(cd "$app/../../../.." && pwd)/baros-verify-source.txt"  # <dd>/Build/Products/<cfg>/Baros.app
  if [ -f "$stamp_file" ]; then
    built="$(cat "$stamp_file")"
    if ! now="$("$here/source-stamp.sh")"; then
      fail "source-stamp.sh failed; can't tell whether the build is current"
    elif [ "$built" = "$now" ]; then
      ok "build matches the checkout ($now)"
    else
      fail "build is stale (built from '$built', checkout is '$now'); rerun build.sh"
    fi
  else
    fail "no source stamp beside the build; build with build.sh so staleness can be checked"
  fi
else
  fail "no app at $app; run build.sh first"
fi

container="$(xcrun simctl get_app_container "$udid" "$bundle" app 2>/dev/null)"
if [ -z "$container" ]; then
  fail "$bundle is not installed on $udid; install it with agent-device install"
elif [ -d "$app" ]; then
  # Every file in the bundle: Debug code lives in Baros.debug.dylib, and assets and the
  # Live Activity extension can change on their own.
  manifest() { (cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum); }
  if ! built_manifest="$(manifest "$app")" || ! installed_manifest="$(manifest "$container")"; then
    fail "couldn't read the built or installed bundle to compare them"
  elif [ "$built_manifest" = "$installed_manifest" ]; then
    ok "installed app is this build ($(printf '%s\n' "$built_manifest" | wc -l | tr -d ' ') files match)"
  else
    differ="$(diff <(printf '%s\n' "$built_manifest") <(printf '%s\n' "$installed_manifest") | sed -n 's/^[<>] [0-9a-f]*  //p' | sort -u | head -5 | tr '\n' ' ')"
    fail "installed app differs from this build (e.g. $differ); reinstall with agent-device install"
  fi
fi

[ "$fails" -eq 0 ] && echo "doctor: ready" || echo "doctor: $fails check(s) failed"
exit "$fails"
