#!/usr/bin/env bash
# The full test run: the only command that runs the whole `swift test` suite before a merge.
# `--final` always runs it on a GitHub Mac via scripts/cloud_full_run.py.
# Table "Where checks run" in docs/architecture/TESTING_STRATEGY.md.
#
# --filter <suite> runs one local selection under the external hang watchdog
# (scripts/swift_test_watchdog.py) and private temporary folder (scripts/test_files.py).
# --diagnostic --reason <text> runs the whole suite locally in parallel
# (scripts/run_tests_in_parallel.py) without touching the final-run record.
#
# ControlsContractGuardTests is skipped: its one test only runs scripts/check_controls_contract.sh
# and checks the exit status. The required GitHub check `Controls Contract` runs that same script
# on every pull request that changes anything besides docs (scripts/ci_needs_build.sh), and its
# self-test (scripts/test_controls_contract.sh).
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
cd "$repo_root"

usage_error() {
  echo "Full swift suite not started. During development use --filter <suite>. After the review passed, use --final once on that commit. For full diagnostics use --diagnostic --reason '<why>'." >&2
  exit 2
}

mode=""
reason=""
filter_args=()

if [[ $# -eq 1 && "$1" == "--final" ]]; then
  mode="final"
elif [[ $# -eq 3 && "$1" == "--final" && "$2" == "--without-review" && -n "${3//[[:space:]]/}" ]]; then
  mode="final"
  reason="$3"
elif [[ $# -eq 3 && "$1" == "--diagnostic" && "$2" == "--reason" && -n "${3//[[:space:]]/}" ]]; then
  mode="diagnostic"
  reason="$3"
elif [[ $# -eq 2 && "$1" == "--filter" && -n "${2//[[:space:]]/}" ]]; then
  mode="filter"
  filter_args=("$1" "$2")
else
  usage_error
fi

if [[ "$mode" == "final" ]]; then
  exec python3 -u - "$script_dir" "$reason" <<'PY'
import subprocess
import sys

sys.path.insert(0, sys.argv[1])
import cloud_full_run
import delivery_evidence

reason = sys.argv[2] or None
try:
    head = delivery_evidence.candidate()
    delivery_evidence.require_review(head, reason)
    print(f"[tests] final swift verification at {head}", flush=True)
    status = cloud_full_run.run(head)
    if reason is not None:
        delivery_evidence.print_record("full-swift", head, status, "github")
    sys.exit(status)
except (OSError, subprocess.CalledProcessError, ValueError) as error:
    print(f"[tests] Cannot verify this candidate: {error}", file=sys.stderr)
    sys.exit(2)
PY
fi

if [[ "$mode" == "diagnostic" ]]; then
  export SPINLAB_TEST_DIAGNOSTIC=1
  echo "[tests] diagnostic only (swift): $reason"
  rm -rf "$repo_root/.build/spinlab-diagnostic-logs"
fi

watchdog() { python3 -u "$script_dir/test_files.py" -- python3 -u "$script_dir/swift_test_watchdog.py" -- "$@"; }

code="$(python3 "$script_dir/run_tests_in_parallel.py" --print-code)"

build_start=$SECONDS
watchdog swift build --build-tests
build_sec=$((SECONDS - build_start))
echo "[run_full_tests] build took ${build_sec}s"

test_start=$SECONDS
status=0
if [[ "$mode" == "diagnostic" && "${SPINLAB_TEST_WORKERS:-}" != "1" ]]; then
  python3 -u "$script_dir/test_files.py" -- python3 -u "$script_dir/run_tests_in_parallel.py" --skip ControlsContractGuardTests --code "$code" || status=$?
else
  watchdog swift test --skip-build --skip ControlsContractGuardTests "${filter_args[@]}" || status=$?
fi
echo "[run_full_tests] build took ${build_sec}s, tests took $((SECONDS - test_start))s"
exit "$status"
