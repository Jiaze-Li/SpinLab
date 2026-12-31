#!/bin/zsh
# Single-command runner for SpinLab isolated GUI validation sessions (single or dual launch).
# Reuses ONE session-scoped virtual display across Launch 1 + Launch 2 (created before Launch 1,
# removed only after all test processes exit). Cleans up owned resources on abnormal exit.
#
# Usage:
#   run_session.sh --app <SpinLabGUITest.app> --fixture <dir> --run-dir <dir> \
#     --flow <flow1.js> [--flow2 <flow2.js>] [--preset <empty|library|3w-batch>] \
#     [--mode <virtual-display|background>] [--vd-state <task_vd.json>] \
#     [--phase1 <launch1|launch2>] [--phase2 <launch1|launch2>] \
#     [--shots <dir>] [--shots2 <dir>] [--require-mappings] [--skip-preflight] [--label <name>]
set -euo pipefail

HERE="${0:A:h}"
. "$HERE/_safety.sh"
TIMELINE_PY="$HERE/timeline.py"

APP=""
FX=""
RUN_DIR=""
FLOW1=""
FLOW2=""
PRESET=""
MODE="virtual-display"
SHARED_VD_STATE="${SPINLAB_GUI_VD_STATE:-}"
PHASE1="launch1"
PHASE2="launch2"
SHOTS1=""
SHOTS2=""
REQUIRE_MAPPINGS=0
SKIP_PREFLIGHT=0
LABEL="session"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) APP="${2:A}"; shift 2 ;;
    --fixture) FX="${2:A}"; shift 2 ;;
    --run-dir) RUN_DIR="${2:A}"; shift 2 ;;
    --flow) FLOW1="${2:A}"; shift 2 ;;
    --flow2) FLOW2="${2:A}"; shift 2 ;;
    --preset) PRESET="$2"; shift 2 ;;
    --mode) MODE="$2"; shift 2 ;;
    --vd-state) SHARED_VD_STATE="${2:A}"; shift 2 ;;
    --phase1) PHASE1="$2"; shift 2 ;;
    --phase2) PHASE2="$2"; shift 2 ;;
    --shots) SHOTS1="${2:A}"; shift 2 ;;
    --shots2) SHOTS2="${2:A}"; shift 2 ;;
    --require-mappings) REQUIRE_MAPPINGS=1; shift ;;
    --skip-preflight) SKIP_PREFLIGHT=1; shift ;;
    --label) LABEL="$2"; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

[[ -n "$APP" && -n "$FX" && -n "$RUN_DIR" && -n "$FLOW1" ]] || {
  echo "usage: $0 --app <app> --fixture <dir> --run-dir <dir> --flow <f1.js> [--flow2 <f2.js>] [--preset <p>] [--mode <virtual-display|background>] [--shots <dir>] [--shots2 <dir>] [--require-mappings]" >&2
  exit 2
}
case "$MODE" in
  virtual-display|background) ;;
  *) echo "refuse: unknown --mode '$MODE' (expected virtual-display or background)" >&2; exit 2 ;;
esac
[[ -f "$FLOW1" ]] || { echo "refuse: missing flow $FLOW1" >&2; exit 2; }
[[ -z "$FLOW2" || -f "$FLOW2" ]] || { echo "refuse: missing flow2 $FLOW2" >&2; exit 2; }

gui_val_require_guest_or_host_auth "run_session ($MODE)" || exit 77
mkdir -p "$RUN_DIR"
TIMELINE="$RUN_DIR/timeline.jsonl"
: > "$TIMELINE"
VD_STATE=""
VD_OWNED=0
if [[ -n "$SHARED_VD_STATE" ]]; then
  VD_STATE="$SHARED_VD_STATE"
  VD_OWNED=0
  MODE="virtual-display"
elif [[ "$MODE" == "virtual-display" ]]; then
  VD_STATE="$RUN_DIR/vd_state.json"
  VD_OWNED=1
fi
PROD_BEFORE="$RUN_DIR/prod_before.txt"
ACTIVE_RUN_JSON=""
ACTIVE_PID=""
ACTIVE_PID_START=""
ACTIVE_PID_EXE=""
FINISHED_RECORDS=()

log_tl() {
  local event="$1" phase="$2"
  shift 2
  python3 "$TIMELINE_PY" log "$TIMELINE" --event "$event" --phase "$phase" "$@" >/dev/null 2>&1 || true
}

CLEANUP_DONE=0
CLEANUP_RM_RC=0
cleanup_all() {
  local rc="${1:-$?}"
  [[ $CLEANUP_DONE -eq 1 ]] && return 0
  CLEANUP_DONE=1
  trap - INT TERM
  set +e
  # 1. If a launch is still active and has a run.json, finish it cleanly (releases lock & stops monitor).
  if [[ -n "$ACTIVE_RUN_JSON" && -f "$ACTIVE_RUN_JSON" ]]; then
    local lock_owner
    lock_owner=$(cat "$HOME/Library/Caches/spinlab-gui-validation.lock/run" 2>/dev/null || true)
    if [[ "$lock_owner" == "$ACTIVE_RUN_JSON" ]]; then
      "$HERE/finish.sh" "$ACTIVE_RUN_JSON" "$PROD_BEFORE" >/dev/null 2>&1 || true
    fi
  fi
  # 2. Ensure any owned test PID (identity-verified by start time + executable path) has exited before removing VD.
  if [[ -n "$ACTIVE_PID" ]]; then
    kill_verified_pid "$ACTIVE_PID" "$ACTIVE_PID_START" "$ACTIVE_PID_EXE" || true
  fi
  for rec in "${FINISHED_RECORDS[@]:-}"; do
    [[ -n "$rec" ]] || continue
    local fp="${rec%%|*}"
    local frest="${rec#*|}"
    local fstart="${frest%%|*}"
    local fexe="${frest#*|}"
    kill_verified_pid "$fp" "$fstart" "$fexe" || true
  done
  # 3. Remove virtual display ONLY if THIS session created it (never remove a task-scoped shared VD).
  if [[ $VD_OWNED -eq 1 && -n "$VD_STATE" && -f "$VD_STATE" ]]; then
    "$HERE/session_vd.sh" remove "$VD_STATE" --timeline "$TIMELINE" || CLEANUP_RM_RC=$?
  fi
  if [[ $rc -ne 0 ]]; then
    log_tl "session_aborted" "session" --ok=false --detail="exit_code=$rc"
  elif [[ $CLEANUP_RM_RC -ne 0 ]]; then
    log_tl "session_aborted" "session" --ok=false --detail="vd_remove_failed_exit_code=$CLEANUP_RM_RC"
  fi
  python3 "$TIMELINE_PY" summary "$TIMELINE" || true
}
trap 'cleanup_all 130; exit 130' INT
trap 'cleanup_all 143; exit 143' TERM

T_START_MS=$(python3 -I -c 'import time; print(int(time.time()*1000))')
log_tl "session_start" "session" --ok true --detail "label=$LABEL mode=$MODE"

# 1. Preflight checks (lock, Cua permissions, fixture markers, rules, mappings, selftest).
if [[ $SKIP_PREFLIGHT -eq 0 ]]; then
  PF_ARGS=()
  [[ -n "$PRESET" ]] && PF_ARGS+=(--preset "$PRESET")
  [[ $REQUIRE_MAPPINGS -eq 1 ]] && PF_ARGS+=(--require-mappings)
  PF_ARGS+=("$APP" "$FX")
  "$HERE/preflight.sh" "${PF_ARGS[@]}"
  log_tl "preflight_passed" "session" --ok true
fi

# 2. Record production content fingerprint before anything launches.
"$HERE/prod_fingerprint.sh" > "$PROD_BEFORE"
log_tl "prod_fingerprint_before" "session" --ok true

# 3. Reuse a task-scoped virtual display if provided, OR create ONE session-scoped display.
if [[ "$MODE" == "virtual-display" ]]; then
  if [[ $VD_OWNED -eq 0 ]]; then
    "$HERE/session_vd.sh" status "$VD_STATE" || {
      log_tl "vd_shared_not_alive" "session" --ok=false --detail="$VD_STATE"
      echo "FAIL: shared task virtual display not ready: $VD_STATE" >&2
      exit 1
    }
    log_tl "vd_shared_reused" "session" --ok=true --detail="$VD_STATE"
  else
    rm -f "$VD_STATE"
    "$HERE/session_vd.sh" create "$VD_STATE" --session "spinlab-sess-${LABEL}-$$" --timeline "$TIMELINE"
  fi
fi

run_one_phase() {
  local phase_name="$1"
  local flow_path="$2"
  local shots_dir="$3"
  local run_json="$RUN_DIR/${phase_name}.json"
  ACTIVE_RUN_JSON="$run_json"

  local launch_env=(
    "SPINLAB_GUI_TIMELINE=$TIMELINE"
    "SPINLAB_GUI_PHASE=$phase_name"
  )
  [[ -n "$VD_STATE" ]] && launch_env+=("SPINLAB_GUI_VD_STATE=$VD_STATE")

  local pid
  pid=$(env "${launch_env[@]}" "$HERE/launch.sh" "$APP" "$FX" "$run_json") || {
    echo "PHASE[$phase_name]: FAILED during launch" >&2
    return 1
  }
  ACTIVE_PID="$pid"
  ACTIVE_PID_START=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("start") or "")' "$run_json" 2>/dev/null || true)
  ACTIVE_PID_EXE="$APP/Contents/MacOS/SpinLabGUITest"
  echo "PHASE[$phase_name]: launched pid=$pid"

  local flow_env=(
    "SPINLAB_GUI_TIMELINE=$TIMELINE"
    "SPINLAB_GUI_PHASE=$phase_name"
    "SPINLAB_GUI_EXPECTED_PHASE=$phase_name"
  )
  [[ -n "$VD_STATE" ]] && flow_env+=("SPINLAB_GUI_VD_STATE=$VD_STATE")
  [[ -n "$shots_dir" ]] && { mkdir -p "$shots_dir"; flow_env+=("SPINLAB_GUI_SHOTS_DIR=$shots_dir"); }

  local flow_rc=0
  env "${flow_env[@]}" "$HERE/run_flow.sh" "$run_json" "$flow_path" || flow_rc=$?

  local finish_rc=0
  "$HERE/finish.sh" "$run_json" "$PROD_BEFORE" || finish_rc=$?
  FINISHED_RECORDS+=("${pid}|${ACTIVE_PID_START}|${ACTIVE_PID_EXE}")
  ACTIVE_RUN_JSON=""
  ACTIVE_PID=""
  ACTIVE_PID_START=""
  ACTIVE_PID_EXE=""

  if [[ $flow_rc -ne 0 ]]; then
    echo "PHASE[$phase_name]: FAILED (flow_rc=$flow_rc, finish_rc=$finish_rc)" >&2
    return $flow_rc
  fi
  if [[ $finish_rc -ne 0 ]]; then
    echo "PHASE[$phase_name]: FAILED (finish_rc=$finish_rc)" >&2
    return $finish_rc
  fi
  echo "PHASE[$phase_name]: PASS"
  return 0
}

SESSION_RC=0
# 4. Run Launch 1.
run_one_phase "$PHASE1" "$FLOW1" "$SHOTS1" || SESSION_RC=$?
# 5. Optional Launch 2 (reuses the SAME fixture and SAME virtual display).
if [[ $SESSION_RC -eq 0 && -n "$FLOW2" ]]; then
  # optional step between the launches (a script of this folder: edits made while the app is closed)
  if [[ -n "${SPINLAB_GUI_BETWEEN_SCRIPT:-}" ]]; then
    [[ "${SPINLAB_GUI_BETWEEN_SCRIPT:h}" == "$HERE" && -x "$SPINLAB_GUI_BETWEEN_SCRIPT" ]] || { echo "refuse: between-script must be an executable in $HERE" >&2; SESSION_RC=1; }
    [[ $SESSION_RC -ne 0 ]] || "$SPINLAB_GUI_BETWEEN_SCRIPT" "$APP" "$FX" "$RUN_DIR" || SESSION_RC=$?
  fi
fi
if [[ $SESSION_RC -eq 0 && -n "$FLOW2" ]]; then
  run_one_phase "$PHASE2" "$FLOW2" "${SHOTS2:-$SHOTS1}" || SESSION_RC=$?
fi
# 6. Remove virtual display ONLY if THIS session created it (task-scoped VDs are removed once at task end).
if [[ $SESSION_RC -eq 0 && $VD_OWNED -eq 1 && -n "$VD_STATE" && -f "$VD_STATE" ]]; then
  "$HERE/session_vd.sh" remove "$VD_STATE" --timeline "$TIMELINE" || SESSION_RC=$?
fi
if [[ $SESSION_RC -eq 0 ]]; then
  T_END_MS=$(python3 -I -c 'import time; print(int(time.time()*1000))')
  WALL_MS=$((T_END_MS - T_START_MS))
  log_tl "session_passed" "session" --ok=true --detail="wall_ms=$WALL_MS"
  echo "SESSION: PASS label=$LABEL mode=$MODE wall_ms=$WALL_MS"
fi
cleanup_all "$SESSION_RC"
if [[ $SESSION_RC -eq 0 && $CLEANUP_RM_RC -ne 0 ]]; then
  exit "$CLEANUP_RM_RC"
fi
exit "$SESSION_RC"
