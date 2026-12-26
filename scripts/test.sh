#!/usr/bin/env bash
# Runs the test suite. Same as `swift test`, plus the flags Command Line Tools need (see toolchain.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/toolchain.sh
swift test ${SWIFT_TEST_FLAGS[@]+"${SWIFT_TEST_FLAGS[@]}"} "$@"
