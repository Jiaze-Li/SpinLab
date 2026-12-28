#!/usr/bin/env bash
# The full test run: the only command that runs the whole `swift test` suite before a merge. On Jack's Mac
# it runs here, or on a GitHub Mac when one is free before his. Where there is no Swift, or in a sandbox, --final runs it on
# a GitHub Mac (scripts/cloud_full_run.py for both).
# Table "Where checks run" in docs/architecture/TESTING_STRATEGY.md.
#
# Builds first, then runs every test without rebuilding, under the external hang watchdog
# (scripts/swift_test_watchdog.py), and prints how long each step took. With --final the
# tests run in several test processes at once (scripts/run_tests_in_parallel.py: every test
# exactly once, and the run fails if fewer ran than `swift test list` lists), because one process
# keeps under one CPU core busy. After a failed run, the next --final run selects only the
# groups that have not passed when the code is unchanged, and the failed groups first when it changed
# (SPINLAB_TEST_ALL_CHUNKS=1 runs everything regardless). SPINLAB_TEST_WORKERS=1 runs them in one process instead.
# --filter <suite> runs one selection. --diagnostic --reason <text> runs the whole suite separately.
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

# Coordinate across worktrees and wait for macOS Game Mode / foreground games.
# See scripts/test_machine_guard.py and docs/architecture/TESTING_STRATEGY.md.
if [[ "${1:-}" != "--spinlab-guarded" ]]; then
  exec python3 -u "$script_dir/test_machine_guard.py" --swift-suite "$@"
fi
shift

# Only the last run's logs are kept, and only when it failed.
if [[ $# -eq 0 ]]; then
  if [[ "${SPINLAB_TEST_DIAGNOSTIC:-}" == 1 ]]; then
    rm -rf "$repo_root/.build/spinlab-diagnostic-logs"
  else
    rm -rf "$repo_root/.build/spinlab-test-logs"
  fi
fi

watchdog() { python3 -u "$script_dir/swift_test_watchdog.py" -- "$@"; }

# Read before the build, so a rerun can prove that its test binary holds the same code.
code="$(python3 "$script_dir/run_tests_in_parallel.py" --print-code)"

build_start=$SECONDS
watchdog swift build --build-tests
build_sec=$((SECONDS - build_start))
echo "[run_full_tests] build took ${build_sec}s"

test_start=$SECONDS
status=0
if [[ $# -eq 0 && "${SPINLAB_TEST_WORKERS:-}" != "1" ]]; then
  python3 -u "$script_dir/run_tests_in_parallel.py" --skip ControlsContractGuardTests --code "$code" || status=$?
else
  watchdog swift test --skip-build --skip ControlsContractGuardTests "$@" || status=$?
fi
echo "[run_full_tests] build took ${build_sec}s, tests took $((SECONDS - test_start))s"
exit "$status"
