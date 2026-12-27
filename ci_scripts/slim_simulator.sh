#!/usr/bin/env bash
#
# Usage: slim_simulator.sh UDID
#
# Turns off the simulator services listed in simulator-services.json before a shut-down simulator
# boots. On GitHub's 3-core runners those services compete with the tests for the CPU.
#
# This only makes the tests faster. If it can't be done, the tests run on the normal simulator.

set -euo pipefail

readonly VERSION=0.19.0
readonly SHA256=62df7aab1f5800688a030920f208265832a15face4f1ee230b1d4b0dfb45b92f
readonly URL="https://github.com/MobAI-App/simslim/releases/download/v${VERSION}/simslim-v${VERSION}-macos-arm64.tar.gz"

udid="${1:?usage: slim_simulator.sh UDID}"
profile="$(cd "$(dirname "$0")" && pwd)/simulator-services.json"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

slim() {
  curl --fail --silent --show-error --location --retry 3 --max-time 60 --output "${work}/simslim.tar.gz" "${URL}" &&
    echo "${SHA256}  ${work}/simslim.tar.gz" | shasum -a 256 --check - &&
    tar -xzf "${work}/simslim.tar.gz" -C "${work}" &&
    "$(find "${work}" -type f -name simslim)" on "${udid}" --no-boot --profile "${profile}"
}

if ! slim; then
  echo "::warning::Could not turn off unused simulator services, so the tests will run slower."
fi
