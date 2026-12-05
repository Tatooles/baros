#!/usr/bin/env bash
# Read-only: is this simulator + build worth driving? Changes nothing.
# Usage: doctor.sh <simulator-udid> <path-to-Baros.app>
# Exit 0 when every check passes; each failing check prints FAIL with what to do.
set -uo pipefail
udid="${1:?usage: doctor.sh <simulator-udid> <path-to-Baros.app>}"
app="${2:?usage: doctor.sh <simulator-udid> <path-to-Baros.app>}"
here="$(cd "$(dirname "$0")" && pwd)"
bundle=com.kevintatooles.LiftingLog.dev
fails=0
ok()   { echo "ok    $*"; }
fail() { echo "FAIL  $*"; fails=$((fails + 1)); }

pool="$HOME/.claude/simulator-pool.json"
if [ -f "$pool" ]; then
  if grep -q "\"$udid\"" "$pool"; then ok "simulator $udid is in the shared pool"
  else fail "simulator $udid is not in $pool; pick a pool device, never a new one"; fi
fi

state="$(xcrun simctl list devices -j | python3 -c '
import json, sys
u = sys.argv[1]
for devs in json.load(sys.stdin)["devices"].values():
    for d in devs:
        if d["udid"] == u:
            print(d["state"], d["name"], sep="|")
' "$udid")"
case "$state" in
  Booted*) ok "simulator booted: ${state#*|}";;
  "") fail "no simulator with udid $udid";;
  *) fail "simulator not booted (${state%%|*}); open it with device_open";;
esac

guard="$HOME/.claude/hooks/simulator-storage-guard.py"
if [ -f "$guard" ]; then
  python3 "$guard" status | python3 -c '
import json, sys
u = sys.argv[1]
lease = json.load(sys.stdin).get("leases", {}).get(u)
print("lease " + (json.dumps(lease) if lease else "none (a Claude session reserves it on its first simulator call)"))
' "$udid" | sed 's/^/info  /'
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
    built="$(cat "$stamp_file")"; now="$("$here/source-stamp.sh")"
    [ "$built" = "$now" ] && ok "build matches the checkout ($now)" \
      || fail "build is stale (built from '$built', checkout is '$now'); rerun build.sh"
  else
    fail "no source stamp beside the build; build with build.sh so staleness can be checked"
  fi
else
  fail "no app at $app; run build.sh first"
fi

container="$(xcrun simctl get_app_container "$udid" "$bundle" app 2>/dev/null)"
if [ -n "$container" ] && [ -d "$app" ]; then
  if [ "$(shasum "$container/Baros" | cut -d' ' -f1)" = "$(shasum "$app/Baros" | cut -d' ' -f1)" ]; then
    ok "installed app is this build"
  else
    fail "installed app differs from this build; reinstall with agent-device install"
  fi
elif [ -z "$container" ]; then
  fail "$bundle is not installed on $udid; install it with agent-device install"
fi

[ "$fails" -eq 0 ] && echo "doctor: ready" || echo "doctor: $fails check(s) failed"
exit "$fails"
