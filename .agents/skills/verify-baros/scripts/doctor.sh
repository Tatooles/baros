#!/usr/bin/env bash
# Read-only: is this simulator + build worth driving? Changes nothing, including lease state.
# Usage: [AD_SESSION=<session>] doctor.sh <simulator-udid> [<path-to-Baros.app>]
#   Without an app path it checks only whether the device is free. Run it that way before device_open.
#   With an app path, run it after installing the build (SKILL.md -> Launch step 3).
#   AD_SESSION is agentDevice.session from device_open; it lets the doctor recognize your own claim.
# Exit 0 when every check passes; each failing check prints FAIL with what to do.
set -uo pipefail
udid="$(printf '%s' "${1:?usage: doctor.sh <simulator-udid> [<path-to-Baros.app>]}" | tr a-f A-F)"
app="${2:-}"
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(git -C "$here" rev-parse --show-toplevel)"
bundle=com.kevintatooles.LiftingLog.dev
fails=0
ok()   { echo "ok    $*"; }
info() { echo "info  $*"; }
fail() { echo "FAIL  $*"; fails=$((fails + 1)); }
done_checks() {
  [ "$fails" -eq 0 ] && echo "doctor: ready" || echo "doctor: $fails check(s) failed"
  exit "$fails"
}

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
  # Shared, device-wide settings. The pool's normal values are light and large.
  info "simulator appearance $(xcrun simctl ui "$udid" appearance 2>/dev/null || echo unknown), text size $(xcrun simctl ui "$udid" content_size 2>/dev/null || echo unknown)"
elif [ -n "$app" ]; then
  fail "$sim_name is $sim_state; open it with device_open"
else
  info "$sim_name is $sim_state; device_open boots it"
fi

# Raw guard state, read without running the guard (its `status` command reaps idle leases).
# Each Python check prints its lines and exits with its failure count.
lease_file="$HOME/.claude/simulator-pool-state.json"
if [ -f "$lease_file" ]; then
  ancestors=""; p=$$
  while [ -n "$p" ] && [ "$p" -gt 1 ]; do ancestors="$ancestors $p"; p="$(ps -o ppid= -p "$p" | tr -d ' ')"; done
  python3 -c '
import json, os, sys, time
lease_file, udid, ancestors, pool = sys.argv[1], sys.argv[2], sys.argv[3].split(), sys.argv[4]
try:
    lease = json.load(open(lease_file)).get("leases", {}).get(udid)
except Exception as e:
    print("info  could not read %s (%s); the guard still blocks a leased device" % (lease_file, e))
    sys.exit(0)
if not lease:
    print("ok    no lease recorded; the storage hook reserves it on your first simulator call")
    sys.exit(0)
try:
    idle_limit = float(json.load(open(pool)).get("idleReleaseMinutes", 10)) * 60
except Exception:
    idle_limit = 600
session, pid = lease.get("session", "?"), str(lease.get("pid"))
idle_min = (time.time() - lease.get("last_used", time.time())) // 60
mine = os.environ.get("CLAUDE_CODE_SESSION_ID")
try:
    os.kill(int(pid), 0); alive = True
except (ValueError, ProcessLookupError):
    alive = False
except PermissionError:
    alive = True
if mine and session == mine:
    print("ok    leased by this session (%s)" % session)
elif not alive:
    print("info  lease by %s, whose process %s is gone; the guard releases it on the next simulator call" % (session, pid))
elif idle_min * 60 >= idle_limit:
    print("info  lease by %s has been idle %d min; the guard releases it on the next simulator call, unless a process such as xcodebuild test still drives the device" % (session, idle_min))
elif pid in ancestors:
    # Codex sessions share one app-server process, so a shared pid does not prove the lease is yours.
    print("info  leased by session %s through this agent process; if that is not your session, pick another pool slot" % session)
else:
    print("FAIL  leased by session %s (pid %s, idle %d min); pick another pool slot. Never install over its app." % (session, pid, idle_min))
    sys.exit(1)
' "$lease_file" "$udid" "$ancestors" "$HOME/.claude/simulator-pool.json"
  fails=$((fails + $?))
fi

# agent-device keeps its own claim per device, separate from the lease above. `device status`
# reads the claim files without contacting the daemon, and its devices list says whether a new
# session can open the device (acquirable) or what blocks it (blockedBy). The $AD launcher
# refuses `device`, so call agent-device's entry point directly.
agd="${AGENT_DEVICE_JS:-$(ls -d "$HOME"/.t3/tools/agent-device/*/node_modules/agent-device/bin/agent-device.mjs 2>/dev/null | sort -V | tail -1)}"
if [ -n "$agd" ] && [ -f "$agd" ] && command -v node >/dev/null; then
  status_json="$(node "$agd" device status --platform ios --udid "$udid" --json 2>/dev/null)"
  python3 -c '
import json, os, sys, time
udid, repo, mine = sys.argv[1], os.path.realpath(sys.argv[2]), os.environ.get("AD_SESSION", "")
try:
    devices = json.load(sys.stdin)["data"]["devices"]
except Exception:
    print("info  could not read agent-device `device status`; if open fails with DEVICE_IN_USE, quote its error")
    sys.exit(0)
devices = [d for d in devices if d.get("deviceKey", "").upper().endswith(udid)]
if not devices:
    print("ok    no agent-device session claims this device")
failed = 0
for d in devices:
    o = d.get("owner") or {}
    session, ws = o.get("session", "?"), o.get("workspace") or ""
    events = os.path.join(o.get("stateDir") or "", "sessions", session, "events.ndjson")
    idle = ""
    if os.path.exists(events):
        idle = ", last command %d min ago" % ((time.time() - os.path.getmtime(events)) // 60)
    gone = "" if not ws or os.path.isdir(ws) else " (that worktree no longer exists)"
    who = "agent-device session %s from %s%s%s" % (session, ws or "an unknown workspace", gone, idle)
    if d.get("acquirable"):
        print("ok    no claim blocks this device" + ("; open reclaims a dead owner: " + who if o else ""))
    elif mine and session == mine:
        print("ok    claimed by your session %s" % session)
    elif not mine and ws and os.path.realpath(ws) == repo:
        # Another thread in this worktree has its own session, so a matching worktree does not prove the claim is yours.
        print("info  claimed by session %s from this checkout%s. Set AD_SESSION to the session device_open returned to confirm it is yours." % (session, idle))
    else:
        print("FAIL  claimed by %s (blocked by %s); open fails with DEVICE_IN_USE. Pick another pool slot. Never close or release it." % (who, d.get("blockedBy", "?")))
        failed += 1
sys.exit(failed)
' "$udid" "$repo" <<<"$status_json"
  fails=$((fails + $?))
else
  info "agent-device not found; can't check its device claims"
fi

[ -n "$app" ] || done_checks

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

done_checks
