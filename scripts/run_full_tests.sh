#!/usr/bin/env bash
# The local full test run: the only place the whole `swift test` suite runs. GitHub runs the
# script checks instead, so nothing runs in both places (table "Where checks run" in
# docs/architecture/TESTING_STRATEGY.md).
#
# Builds first, then runs every test without rebuilding, each step under the external hang
# watchdog (scripts/swift_test_watchdog.py), and prints how long each step took. Arguments are
# passed to `swift test`; parallelism is unchanged.
#
# ControlsContractGuardTests is skipped: its one test only runs scripts/check_controls_contract.sh
# and checks the exit status. The required GitHub check `Controls Contract` runs that same script
# on every pull request that changes anything besides docs (scripts/ci_needs_build.sh), and its
# self-test (scripts/test_controls_contract.sh). Run the
# script directly to check it locally. The other Controls Contract tests still run here.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
cd "$repo_root"

watchdog() { python3 -u "$script_dir/swift_test_watchdog.py" -- "$@"; }

build_start=$SECONDS
watchdog swift build --build-tests
build_sec=$((SECONDS - build_start))
echo "[run_full_tests] build took ${build_sec}s"

test_start=$SECONDS
status=0
watchdog swift test --skip-build --skip ControlsContractGuardTests "$@" || status=$?
echo "[run_full_tests] build took ${build_sec}s, tests took $((SECONDS - test_start))s"
exit "$status"
