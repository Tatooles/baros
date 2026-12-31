#!/usr/bin/env bash
# Runs the CI checks that cover what this branch changed since it left origin/main.
# Includes uncommitted and untracked files. Hosted BarosTests and BarosUITests need a
# simulator, so this builds them but leaves running them to you (AGENTS.md → Testing).
#
#   scripts/check-changed.sh [--base <ref>] [--skip-build]
#
# The build goes in .build/check-changed-DerivedData, which is git-ignored and removed with the
# worktree; set DERIVED_DATA to build somewhere else.

set -uo pipefail

cd "$(git rev-parse --show-toplevel)" || exit 1

base_ref="origin/main"
skip_build=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --base) base_ref="${2:?--base needs a ref}"; shift 2 ;;
    --skip-build) skip_build=true; shift ;;
    -h|--help) sed -n '2,9p' scripts/check-changed.sh | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

if [[ "$base_ref" == "origin/main" ]]; then
  git fetch --quiet origin main 2>/dev/null || echo "Couldn't fetch origin/main; comparing with the local copy."
fi
if ! git rev-parse --verify --quiet "${base_ref}^{commit}" >/dev/null; then
  echo "Not a commit: $base_ref" >&2
  exit 2
fi
# The merge base, so commits that landed on the base after this branch started don't count.
base="$(git merge-base "$base_ref" HEAD)" || exit 2

# -z prints paths raw; without it Git quotes non-ASCII names and the path rules miss them.
# --no-renames keeps a moved file's old path, so moving one out of BarosCore/ still tests it.
if ! tracked="$(git diff --name-only --no-renames -z "$base" | tr '\0' '\n')"; then
  echo "git diff failed against $base" >&2
  exit 2
fi
if ! untracked="$(git ls-files --others --exclude-standard -z | tr '\0' '\n')"; then
  echo "git ls-files failed" >&2
  exit 2
fi
changed="$(printf '%s\n%s\n' "$tracked" "$untracked" | sed '/^$/d' | sort -u)"
if [[ -z "$changed" ]]; then
  echo "No changes since $(git rev-parse --short "$base")."
  exit 0
fi

touches() {
  grep -Eq "$1" <<<"$changed"
}

passed=()
failed=()

record() {
  local name="$1" status="$2"
  if [[ "$status" == 0 ]]; then passed+=("$name"); else failed+=("$name"); fi
}

run() {
  local name="$1" status=0
  shift
  echo
  echo "==> $name"
  "$@" || status=$?
  record "$name" "$status"
}

# Checks that share no files run at the same time. Each writes to its own log, printed whole when
# its turn comes, so the output reads as if they had run one after another.
logs="$(mktemp -d)"
job_names=()
job_pids=()
stop_jobs() {
  local pid
  for pid in ${job_pids[@]+"${job_pids[@]}"}; do
    pkill -TERM -P "$pid" 2>/dev/null
    kill "$pid" 2>/dev/null
  done
}
trap 'rm -rf "$logs"' EXIT
trap 'stop_jobs; exit 130' INT TERM

start() {
  local name="$1"
  shift
  "$@" >"$logs/${#job_names[@]}" 2>&1 &
  job_names+=("$name")
  job_pids+=("$!")
}

finish_started() {
  local i status
  for (( i = 0; i < ${#job_names[@]}; i++ )); do
    status=0
    wait "${job_pids[$i]}" || status=$?
    echo
    echo "==> ${job_names[$i]}"
    cat "$logs/$i"
    record "${job_names[$i]}" "$status"
  done
}

# Only the compiles take a build slot. The tests run on a few cores.
core_build() {
  scripts/build-slot.py swift build --build-tests --package-path BarosCore
}

# The sync simulations take half the suite's time, so they run beside the other tests, each in its
# own process. --filter and --skip take the same pattern, so every test runs exactly once.
core_tests() {
  local simulations='BarosCoreTests\.SyncSimulationTests/' simulated=0 rest=0 pid
  swift test --package-path BarosCore --skip-build --parallel --filter "$simulations" \
    >"$logs/simulations" 2>&1 &
  pid=$!
  swift test --package-path BarosCore --skip-build --skip "$simulations" || rest=$?
  wait "$pid" || simulated=$?
  cat "$logs/simulations"
  [[ "$rest" == 0 && "$simulated" == 0 ]]
}

convex_checks() {
  pnpm install --frozen-lockfile && pnpm run convex:test && pnpm run convex:typecheck
}

support_site_checks() {
  pnpm --dir SupportSite run check && pnpm --dir SupportSite test
}

workflow_contracts() {
  node --test SupportSite/tests/ci-workflows.test.mjs
}

# arm64 only: ConvexMobile ships no x86_64 simulator slice (#384).
app_build() {
  scripts/build-slot.py xcodebuild build-for-testing \
    -project Baros.xcodeproj \
    -scheme Baros \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "${DERIVED_DATA:-.build/check-changed-DerivedData}" \
    -clonedSourcePackagesDirPath "$(scripts/shared-packages.py || echo /dev/null)" \
    -disableAutomaticPackageResolution \
    -quiet \
    ARCHS=arm64 $(scripts/compile-cache.py)
}

# Keep these in step with the path filters in .github/workflows; ci-workflows.test.mjs checks them.
app_paths='^(Baros|BarosCore|BarosLiveActivity|BarosWatch|BarosTests|BarosUITests|Baros\.xcodeproj|LiftingLog\.xcodeproj|Config|scripts/xcode)/|^(convex/auth\.config\.ts|convex/syncSim/merge-vectors\.json|\.github/workflows/app-ci\.yml|ci_scripts/(report_retried_tests\.py|simulator-services\.json|slim_simulator\.sh))$'
convex_paths='^convex/|^(package\.json|pnpm-lock\.yaml|vitest\.config\.ts|\.github/workflows/convex-ci\.yml)$'
support_paths='^SupportSite/|^docs/release/app-store/|^(docs/release/app-store-submission-pack\.md|docs/release/listing\.json|docs/release/listing-approved\.json|BarosUITests/MarketingScreenshotTests\.swift|\.github/workflows/support-site-ci\.yml)$'
workflow_paths='^(\.github/workflows|ci_scripts)/|^scripts/check-changed\.sh$'

run "Test hygiene" node scripts/pr-checks.mjs hygiene --base "$base"

if touches '^scripts/|^\.github/workflows/pr-checks\.yml$'; then
  run "Script tests" node --test scripts/*.test.mjs
fi

# The next two checks both read SupportSite/node_modules, so install it before either starts.
if touches "$support_paths" || touches "$workflow_paths"; then
  run "SupportSite install" pnpm --dir SupportSite install --frozen-lockfile
fi

# CI runs the BarosCore tests for any app change, not only BarosCore/ ones.
if touches "$app_paths"; then
  # A compile uses every core, so the two never overlap. The tests need only a few, so they run
  # beside the app build.
  run "BarosCore build" core_build
  if [[ "${failed[*]-}" != *"BarosCore build"* ]]; then
    start "BarosCore tests" core_tests
  fi
  if [[ "$skip_build" == true ]]; then
    echo
    echo "==> App and test build skipped (--skip-build)"
  else
    start "App and test build" app_build
  fi
fi

if touches "$convex_paths"; then
  start "Convex tests and typecheck" convex_checks
fi

if touches "$support_paths"; then
  start "SupportSite check and tests" support_site_checks
fi

if touches "$workflow_paths"; then
  start "Workflow contract tests" workflow_contracts
fi

if (( ${#job_names[@]} > 0 )); then
  echo
  printf 'Running together: %s\n' "$(IFS=,; echo "${job_names[*]}" | sed 's/,/, /g')"
  finish_started
fi

notes=()
if touches '^(Baros|BarosLiveActivity|BarosWatch|BarosTests|BarosUITests)/'; then
  notes+=("Hosted tests aren't run here: run the affected BarosTests and BarosUITests classes on a simulator (AGENTS.md → Testing).")
fi
if (( ${#notes[@]} > 0 )); then
  echo
  for note in "${notes[@]}"; do echo "$note"; done
fi

echo
# The ${x[@]+...} form keeps bash 3.2 (macOS) from treating an empty array as unset.
for name in ${passed[@]+"${passed[@]}"}; do echo "PASS  $name"; done
for name in ${failed[@]+"${failed[@]}"}; do echo "FAIL  $name"; done
[[ -z "${failed[*]-}" ]]
