#!/bin/zsh
# Single-command runner for SpinLab isolated GUI validation sessions (single or dual launch).
# Reuses ONE session-scoped virtual display across Launch 1 + Launch 2 (created before Launch 1,
# removed only after all test processes exit). Cleans up owned resources on abnormal exit.
#
# Usage:
#   run_session.sh --app <SpinLabGUITest.app> --fixture <dir> --run-dir <dir> \
#     --flow <flow1.js> [--flow2 <flow2.js>] [--preset <empty|library|rt|3w>] \
#     [--mode <virtual-display|background>] [--shots <dir>] [--shots2 <dir>] \
#     [--require-mappings] [--skip-preflight] [--label <name>]
set -euo pipefail

HERE="${0:A:h}"
TIMELINE_PY="$HERE/timeline.py"

APP=""
FX=""
RUN_DIR=""
FLOW1=""
FLOW2=""
PRESET=""
MODE="virtual-display"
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

mkdir -p "$RUN_DIR"
TIMELINE="$RUN_DIR/timeline.jsonl"
: > "$TIMELINE"
VD_STATE=""
[[ "$MODE" == "virtual-display" ]] && VD_STATE="$RUN_DIR/vd_state.json"
PROD_BEFORE="$RUN_DIR/prod_before.txt"
ACTIVE_RUN_JSON=""
ACTIVE_PID=""
FINISHED_PIDS=()

log_tl() {
  local event="$1" phase="$2"
  shift 2
  python3 "$TIMELINE_PY" log "$TIMELINE" --event "$event" --phase "$phase" "$@" >/dev/null 2>&1 || true
}

CLEANUP_DONE=0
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
  # 2. Ensure any owned test PID has exited before removing the virtual display.
  if [[ -n "$ACTIVE_PID" ]] && kill -0 "$ACTIVE_PID" 2>/dev/null; then
    kill "$ACTIVE_PID" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$ACTIVE_PID" 2>/dev/null || break; sleep 0.2; done
  fi
  for p in "${FINISHED_PIDS[@]:-}"; do
    [[ -n "$p" ]] || continue
    if kill -0 "$p" 2>/dev/null; then
      kill "$p" >/dev/null 2>&1 || true
      for _ in 1 2 3 4 5; do kill -0 "$p" 2>/dev/null || break; sleep 0.2; done
    fi
  done
  # 3. Remove session virtual display ONLY if this session created it.
  if [[ -n "$VD_STATE" && -f "$VD_STATE" ]]; then
    "$HERE/session_vd.sh" remove "$VD_STATE" --timeline "$TIMELINE" || true
  fi
  if [[ $rc -ne 0 ]]; then
    log_tl "session_aborted" "session" --ok=false --detail="exit_code=$rc"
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

# 3. Create ONE session-scoped virtual display BEFORE Launch 1 (when mode=virtual-display).
if [[ "$MODE" == "virtual-display" ]]; then
  rm -f "$VD_STATE"
  "$HERE/session_vd.sh" create "$VD_STATE" --session "spinlab-sess-${LABEL}-$$" --timeline "$TIMELINE"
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
  echo "PHASE[$phase_name]: launched pid=$pid"

  local flow_env=(
    "SPINLAB_GUI_TIMELINE=$TIMELINE"
    "SPINLAB_GUI_PHASE=$phase_name"
  )
  [[ -n "$VD_STATE" ]] && flow_env+=("SPINLAB_GUI_VD_STATE=$VD_STATE")
  [[ -n "$shots_dir" ]] && { mkdir -p "$shots_dir"; flow_env+=("SPINLAB_GUI_SHOTS_DIR=$shots_dir"); }

  local flow_rc=0
  env "${flow_env[@]}" "$HERE/run_flow.sh" "$run_json" "$flow_path" || flow_rc=$?

  local finish_rc=0
  "$HERE/finish.sh" "$run_json" "$PROD_BEFORE" || finish_rc=$?
  FINISHED_PIDS+=("$pid")
  ACTIVE_RUN_JSON=""
  ACTIVE_PID=""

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
run_one_phase "launch1" "$FLOW1" "$SHOTS1" || SESSION_RC=$?
# 5. Optional Launch 2 (reuses the SAME fixture and SAME virtual display).
if [[ $SESSION_RC -eq 0 && -n "$FLOW2" ]]; then
  run_one_phase "launch2" "$FLOW2" "${SHOTS2:-$SHOTS1}" || SESSION_RC=$?
fi
# 6. Remove session virtual display AFTER all test processes have exited.
if [[ $SESSION_RC -eq 0 && -n "$VD_STATE" && -f "$VD_STATE" ]]; then
  "$HERE/session_vd.sh" remove "$VD_STATE" --timeline "$TIMELINE" || SESSION_RC=$?
fi
if [[ $SESSION_RC -eq 0 ]]; then
  T_END_MS=$(python3 -I -c 'import time; print(int(time.time()*1000))')
  WALL_MS=$((T_END_MS - T_START_MS))
  log_tl "session_passed" "session" --ok=true --detail="wall_ms=$WALL_MS"
  echo "SESSION: PASS label=$LABEL mode=$MODE wall_ms=$WALL_MS"
fi
cleanup_all "$SESSION_RC"
exit "$SESSION_RC"
