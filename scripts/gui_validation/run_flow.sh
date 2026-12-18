#!/bin/zsh
# Run a cua run_script flow against this run's verified test instance (single session, bounded).
# Fail-closed rules:
#   - Refuses to execute input if virtual display isolation is requested and NOT verified (full containment).
#   - Refuses to execute input if focus_monitor is dead, stale, or recorded a preemption abort signal.
#   - Reuses a session-scoped virtual display (SPINLAB_GUI_VD_STATE) without creating/removing per flow.
# Usage: [SPINLAB_GUI_SHOTS_DIR=<dir>] run_flow.sh <run.json> <flow.js>
set -euo pipefail
[[ $# -eq 2 ]] || { echo "usage: $0 <run.json> <flow.js>" >&2; exit 2; }
HERE="${0:A:h}"
. "$HERE/_verify_run.sh"; FLOW="$2"
TIMELINE_PY="$HERE/timeline.py"
verify_run "$1" || exit 1
[[ $RUN_ALIVE == 1 ]] || { echo "refuse: test instance not running" >&2; exit 1; }
LOCKRUN=$(cat "$HOME/Library/Caches/spinlab-gui-validation.lock/run" 2>/dev/null || true)
[[ "$LOCKRUN" == "${1:A}" ]] || { echo "refuse: this run does not hold the GUI lock" >&2; exit 1; }
cua-driver permissions status --json | python3 -I -c 'import json,sys;d=json.load(sys.stdin);sys.exit(0 if d.get("accessibility") and d.get("screen_recording") else 1)' \
  || { echo "refuse: Cua permissions missing" >&2; exit 1; }
# __SHOTS_DIR__ (optional): where a flow writes its screenshot artifacts; must be an existing directory.
SHOTS="${SPINLAB_GUI_SHOTS_DIR:-}"
[[ -z "$SHOTS" || -d "$SHOTS" ]] || { echo "refuse: SPINLAB_GUI_SHOTS_DIR is not a directory" >&2; exit 1; }
RUN_ABS="${1:A}"
BASE="${RUN_ABS%.json}"
ACTION_LOG="${BASE}.action.log"
FOCUS_PID_FILE="${BASE}.focus.pid"
FOCUS_JSON="${BASE}.focus.json"
FOCUS_ABORT_FILE="${BASE}.focus.abort"
METRICS_FILE="${SPINLAB_GUI_METRICS_FILE:-${BASE}.metrics.jsonl}"
RETRY_ATTEMPT="${SPINLAB_GUI_RETRY_ATTEMPT:-0}"
MODEL_NAME="${SPINLAB_GUI_MODEL:-}"
FLOW_NAME="$(basename "$FLOW")"
RUN_VD_STATE=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("vd_state") or "")' "$RUN_ABS")
RUN_TL=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("timeline") or "")' "$RUN_ABS")
RUN_PHASE=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("phase") or "flow")' "$RUN_ABS")
EXPECTED_PHASE="${SPINLAB_GUI_EXPECTED_PHASE:-$RUN_PHASE}"
VD_STATE="${SPINLAB_GUI_VD_STATE:-$RUN_VD_STATE}"
TL="${SPINLAB_GUI_TIMELINE:-$RUN_TL}"

log_tl() {
  local event="$1"
  shift
  [[ -n "$TL" && -f "$TIMELINE_PY" ]] || return 0
  python3 "$TIMELINE_PY" log "$TL" --event "$event" --phase "$RUN_PHASE" --pid "$PID" "$@" >/dev/null 2>&1 || true
}

# Fail-closed focus monitor health & preemption check before sending any input.
check_focus_gate() {
  local stage="$1"
  if [[ -f "$FOCUS_ABORT_FILE" ]]; then
    local info
    info=$(cat "$FOCUS_ABORT_FILE" 2>/dev/null || echo "unknown")
    log_tl "focus_abort_blocked_input" --ok false --detail "$stage:$info"
    echo "FAIL-CLOSED: preemption detected before $stage; refusing to execute input ($info)" >&2
    return 1
  fi
  if [[ -f "$FOCUS_PID_FILE" ]]; then
    local mon_pid
    mon_pid=$(cat "$FOCUS_PID_FILE" 2>/dev/null || true)
    if [[ -z "$mon_pid" ]] || ! kill -0 "$mon_pid" 2>/dev/null; then
      log_tl "focus_monitor_dead_blocked_input" --ok false --detail "$stage"
      echo "FAIL-CLOSED: focus_monitor not alive before $stage; refusing to execute input" >&2
      return 1
    fi
  else
    log_tl "focus_monitor_missing_blocked_input" --ok false --detail "$stage"
    echo "FAIL-CLOSED: focus_monitor pid file missing before $stage; refusing to execute input" >&2
    return 1
  fi
  if [[ -f "$FOCUS_JSON" ]]; then
    python3 -I -c '
import json, sys, time
d = json.load(open(sys.argv[1]))
if d.get("status") not in ("running", "ok"):
    sys.stderr.write("FAIL-CLOSED: focus_monitor status=" + str(d.get("status")) + "\n")
    sys.exit(1)
if int(d.get("preemption_count", 0)) > 0:
    sys.stderr.write("FAIL-CLOSED: preemption_count=" + str(d.get("preemption_count")) + "\n")
    sys.exit(1)
hb = d.get("heartbeat_mono")
if isinstance(hb, bool) or not isinstance(hb, (int, float)):
    sys.stderr.write(f"FAIL-CLOSED: focus_monitor missing/invalid heartbeat_mono ({hb})\n")
    sys.exit(1)
age = time.clock_gettime(time.CLOCK_MONOTONIC) - float(hb)
if age > 15.0 or age < -5.0:
    sys.stderr.write(f"FAIL-CLOSED: focus_monitor heartbeat stale ({age:.1f}s)\n")
    sys.exit(1)
' "$FOCUS_JSON" || {
      log_tl "focus_state_invalid_blocked_input" --ok false --detail "$stage"
      return 1
    }
  fi
  return 0
}

VD_ENABLED="${SPINLAB_GUI_VIRTUAL_DISPLAY:-0}"
[[ -n "$VD_STATE" ]] && VD_ENABLED="1"
VD_REQUESTED=0
VD_CREATED=0
VD_MOVED=0
VD_VERIFIED=0
VD_ID=""
VD_BOUNDS=""
VD_ACTUAL_BOUNDS=""
VD_ERROR=""
OWN_TEMP_VD=""

cleanup_vd() {
  if [[ -n "$OWN_TEMP_VD" && -f "$OWN_TEMP_VD" ]]; then
    "$HERE/session_vd.sh" remove "$OWN_TEMP_VD" --timeline "$TL" >/dev/null 2>&1 || true
    rm -f "$OWN_TEMP_VD"
  fi
}
WATCH_PID=""
stop_watch() {
  [[ -n "$WATCH_PID" ]] && kill "$WATCH_PID" 2>/dev/null
  [[ -n "$WATCH_PID" ]] && { wait "$WATCH_PID" 2>/dev/null || true; }
  WATCH_PID=""
}
cleanup_all_run_flow() { stop_watch; cleanup_vd; }
trap cleanup_all_run_flow EXIT

if [[ "$VD_ENABLED" == "1" ]]; then
  VD_REQUESTED=1
  if [[ -z "$VD_STATE" ]]; then
    # Standalone per-flow mode: create a temporary session VD and clean it up on exit.
    OWN_TEMP_VD="${BASE}.temp_vd.json"
    rm -f "$OWN_TEMP_VD"
    if "$HERE/session_vd.sh" create "$OWN_TEMP_VD" --session "spinlab-flow-$$" --timeline "$TL" >/dev/null; then
      VD_STATE="$OWN_TEMP_VD"
      VD_CREATED=1
    else
      VD_ERROR="create_failed"
    fi
  else
    VD_CREATED=1
  fi

  if [[ $VD_CREATED -eq 1 ]]; then
    VD_LINE=$("$HERE/session_vd.sh" verify "$VD_STATE" --pid "$PID" --move --timeline "$TL" --phase "$RUN_PHASE" 2>&1) || true
    echo "$VD_LINE"
    VD_ID=$(print -r -- "$VD_LINE" | sed -n 's/.*display_id=\([^ ]*\).*/\1/p')
    VD_BOUNDS=$(print -r -- "$VD_LINE" | sed -n 's/.*display_bounds=\([^ ]*\).*/\1/p')
    VD_ACTUAL_BOUNDS=$(print -r -- "$VD_LINE" | sed -n 's/.*actual_window_bounds=\([^ ]*\).*/\1/p')
    if print -r -- "$VD_LINE" | grep -q 'verified=1'; then
      VD_VERIFIED=1
      print -r -- "$VD_LINE" | grep -q 'moved=1' && VD_MOVED=1 || true
    else
      VD_ERROR=$(print -r -- "$VD_LINE" | sed -n 's/.*error=\(.*\)$/\1/p')
      [[ -z "$VD_ERROR" ]] && VD_ERROR="verify_failed"
    fi
  else
    echo "VD_STATUS: requested=1 created=0 moved=0 verified=0 display_id=none display_bounds=none actual_window_bounds=none error=$VD_ERROR"
  fi

  # FAIL-CLOSED: never execute flow input if virtual display isolation was requested but unverified.
  if [[ $VD_VERIFIED -ne 1 ]]; then
    log_tl "vd_unverified_blocked_input" --ok false --detail "$VD_ERROR"
    echo "FAIL-CLOSED: virtual display isolation requested but not verified ($VD_ERROR); refusing to execute input" >&2
    exit 1
  fi
fi

# FAIL-CLOSED: check focus monitor & preemption before sending input.
check_focus_gate "flow_start" || exit 1

[[ -f "$ACTION_LOG" ]] && print -r -- "flow:${FLOW_NAME}" >> "$ACTION_LOG"
log_tl "flow_start" --detail "$FLOW_NAME"

# Optional: record the content of one settings file while the flow runs (flows cannot read files themselves).
WATCH_OUT="${BASE}.filewatch.jsonl"
if [[ -n "${SPINLAB_GUI_WATCH_FILE:-}" ]]; then
  rm -f "$WATCH_OUT"
  python3 -I "$HERE/file_watch.py" "$SPINLAB_GUI_WATCH_FILE" "$WATCH_OUT" &
  WATCH_PID=$!
  for _ in {1..40}; do [[ -s "$WATCH_OUT" ]] && break; sleep 0.05; done
  [[ -s "$WATCH_OUT" ]] || { echo "FAIL-CLOSED: file watcher did not start" >&2; exit 1; }
fi
FIXTURE_DIR=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("fixture") or "")' "$RUN_ABS")

ARGS=$(FIXTURE_DIR="$FIXTURE_DIR" PID="$PID" FLOW="$FLOW" HELPERS="$HERE/flow_helpers.js" SHOTS="$SHOTS" ACTION_LOG="$ACTION_LOG" VD_BOUNDS="$VD_BOUNDS" EXPECTED_PHASE="$EXPECTED_PHASE" python3 -I - <<'PY'
import json, os
src = open(os.environ["FLOW"], "r", encoding="utf-8").read()
if "// @use-helpers" in src and os.path.isfile(os.environ["HELPERS"]):
    helpers = open(os.environ["HELPERS"], "r", encoding="utf-8").read()
    src = helpers + "\n" + src
script = (
    src.replace("__PID__", os.environ["PID"])
    .replace("__SHOTS_DIR__", os.environ["SHOTS"])
    .replace("__ACTION_LOG__", os.environ["ACTION_LOG"])
    .replace("__VD_BOUNDS__", os.environ["VD_BOUNDS"])
    .replace("__EXPECTED_PHASE__", os.environ["EXPECTED_PHASE"])
)
print(json.dumps({"timeout_ms": 120000, "max_calls": 500, "script": script}))
PY
)
START_MS=$(python3 -I -c 'import time; print(int(time.time()*1000))')
CUA_RC=0
WATCHDOG_OUT="${BASE}.run_script.out"
WATCHDOG_ERR="${BASE}.run_script.err"
WATCHDOG_REASON="${BASE}.watchdog.reason"
rm -f "$WATCHDOG_OUT" "$WATCHDOG_ERR" "$WATCHDOG_REASON"
ARGS="$ARGS" FOCUS_ABORT_FILE="$FOCUS_ABORT_FILE" FOCUS_PID_FILE="$FOCUS_PID_FILE" FOCUS_JSON="$FOCUS_JSON" WATCHDOG_OUT="$WATCHDOG_OUT" WATCHDOG_ERR="$WATCHDOG_ERR" WATCHDOG_REASON="$WATCHDOG_REASON" python3 -I - <<'PY' || CUA_RC=$?
import json, os, signal, subprocess, sys, time

abort_file = os.environ["FOCUS_ABORT_FILE"]
mon_pid_file = os.environ["FOCUS_PID_FILE"]
focus_json = os.environ["FOCUS_JSON"]
out_path = os.environ["WATCHDOG_OUT"]
err_path = os.environ["WATCHDOG_ERR"]
reason_path = os.environ["WATCHDOG_REASON"]
timeout_sec = 180.0

def read_mon_pid():
    try:
        return int(open(mon_pid_file, "r", encoding="utf-8").read().strip())
    except Exception:
        return None

def check_fault():
    if os.path.exists(abort_file):
        try:
            detail = open(abort_file, "r", encoding="utf-8").read().strip()
        except Exception:
            detail = "abort_file_present"
        return f"preemption_abort:{detail}"
    mpid = read_mon_pid()
    if mpid is None:
        return "focus_monitor_pid_missing"
    try:
        os.kill(mpid, 0)
    except OSError:
        return f"focus_monitor_died:pid={mpid}"
    if not os.path.exists(focus_json):
        return "focus_json_missing"
    try:
        d = json.load(open(focus_json, "r", encoding="utf-8"))
    except Exception as exc:
        return f"focus_json_unparseable:{type(exc).__name__}"
    if not isinstance(d, dict):
        return "focus_json_not_object"
    status = d.get("status")
    if status not in ("running", "ok"):
        return f"focus_monitor_status:{status}"
    pc = d.get("preemption_count")
    if isinstance(pc, bool) or not isinstance(pc, (int, float)):
        return f"focus_json_missing_preemption_count:{pc}"
    if int(pc) > 0:
        return f"preemption_count:{int(pc)}"
    hb = d.get("heartbeat_mono")
    if isinstance(hb, bool) or not isinstance(hb, (int, float)):
        return f"focus_json_missing_heartbeat_mono:{hb}"
    age = time.clock_gettime(time.CLOCK_MONOTONIC) - float(hb)
    if age > 15.0 or age < -5.0:
        return f"focus_monitor_heartbeat_stale:{age:.1f}s"
    return None

def terminate_pg(proc):
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except OSError:
        pass
    deadline = time.monotonic() + 0.5
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            return
        time.sleep(0.05)
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except OSError:
        pass
    try:
        proc.wait(timeout=2)
    except Exception:
        pass

with open(out_path, "wb") as fout, open(err_path, "wb") as ferr:
    proc = subprocess.Popen(
        ["cua-driver", "call", "run_script", os.environ["ARGS"]],
        stdout=fout,
        stderr=ferr,
        start_new_session=True,
    )
    deadline = time.monotonic() + timeout_sec
    while proc.poll() is None:
        fault = check_fault()
        if fault:
            terminate_pg(proc)
            with open(reason_path, "w", encoding="utf-8") as rf:
                rf.write(fault)
            sys.stderr.write(f"FAIL-CLOSED: mid-flow watchdog stopped run_script ({fault})\n")
            sys.exit(98)
        if time.monotonic() >= deadline:
            terminate_pg(proc)
            with open(reason_path, "w", encoding="utf-8") as rf:
                rf.write("timeout_180s")
            sys.stderr.write("FAIL-CLOSED: mid-flow watchdog timed out run_script (180s)\n")
            sys.exit(124)
        time.sleep(0.1)
    sys.exit(proc.returncode or 0)
PY
sleep 0.3
stop_watch
RAW=$(cat "$WATCHDOG_OUT" 2>/dev/null || true)
END_MS=$(python3 -I -c 'import time; print(int(time.time()*1000))')
DUR_MS=$((END_MS - START_MS))
if [[ -f "$WATCHDOG_REASON" ]]; then
  W_REASON=$(cat "$WATCHDOG_REASON" 2>/dev/null || echo "watchdog_abort")
  log_tl "mid_flow_abort" --ok=false --detail="$W_REASON"
fi

# Check focus abort immediately after flow execution as well (do not report pass if preempted mid-flow).
POST_FOCUS_OK=1
check_focus_gate "flow_end" || POST_FOCUS_OK=0

# drop the inline screenshot/call log; print only the script result, record metrics, fail unless it says pass
FLOW_RC=0
print -r -- "$RAW" | METRICS_FILE="$METRICS_FILE" FLOW_NAME="$FLOW_NAME" DUR_MS="$DUR_MS" CUA_RC="$CUA_RC" RETRY_ATTEMPT="$RETRY_ATTEMPT" MODEL_NAME="$MODEL_NAME" VD_REQUESTED="$VD_REQUESTED" VD_CREATED="$VD_CREATED" VD_MOVED="$VD_MOVED" VD_VERIFIED="$VD_VERIFIED" VD_ID="$VD_ID" VD_BOUNDS="$VD_BOUNDS" VD_ACTUAL_BOUNDS="$VD_ACTUAL_BOUNDS" VD_ERROR="$VD_ERROR" POST_FOCUS_OK="$POST_FOCUS_OK" python3 -I -c '
import json,os,sys,datetime
raw=sys.stdin.read()
e=os.environ
ts=datetime.datetime.now(datetime.timezone.utc).astimezone().isoformat(timespec="seconds")
def record(ok, reason, flow_metrics=None, driver_calls=None):
    rec={
        "timestamp": ts,
        "flow": e["FLOW_NAME"],
        "duration_ms": int(e["DUR_MS"]),
        "driver_calls": driver_calls,
        "ok": ok,
        "cua_exit_code": int(e["CUA_RC"]),
        "retry_attempt": int(e["RETRY_ATTEMPT"]),
        "focus_ok_after_flow": e["POST_FOCUS_OK"]=="1",
        "virtual_display": {
            "requested": e["VD_REQUESTED"]=="1",
            "created": e["VD_CREATED"]=="1",
            "moved": e["VD_MOVED"]=="1",
            "verified": e["VD_VERIFIED"]=="1",
            "display_id": e["VD_ID"] or None,
            "display_bounds": e["VD_BOUNDS"] or None,
            "actual_window_bounds": e["VD_ACTUAL_BOUNDS"] or None,
            "error": e["VD_ERROR"] or None,
        },
        "model": e["MODEL_NAME"] or None,
        "failure_reason": reason,
        "flow_metrics": flow_metrics,
    }
    try:
        with open(e["METRICS_FILE"], "a", encoding="utf-8") as f:
            f.write(json.dumps(rec, ensure_ascii=False) + "\n")
    except Exception:
        pass
try:
    d=json.loads(raw)
except Exception:
    record(False, "invalid_json_output")
    print(raw.strip(), file=sys.stderr)
    sys.exit(1)
dc = d.get("driver_calls")
for k in ("screenshot_png_b64","calls"): d.pop(k,None)
print(json.dumps(d,indent=1,ensure_ascii=False))
r=d.get("value")
passed=bool(d.get("ok") and isinstance(r,dict) and r.get("pass") is True and e["POST_FOCUS_OK"]=="1")
reason=None if passed else (
    "focus_preemption_or_monitor_failure" if e["POST_FOCUS_OK"]!="1"
    else (d.get("error") or (r.get("error") if isinstance(r,dict) else None) or "flow_did_not_pass")
)
fm=r.get("metrics") if isinstance(r,dict) else None
record(passed, reason, fm, dc)
sys.exit(0 if passed else 1)' || FLOW_RC=$?

log_tl "flow_end" --ok "$([[ $FLOW_RC -eq 0 && $CUA_RC -eq 0 && $POST_FOCUS_OK -eq 1 ]] && echo true || echo false)" --detail "$FLOW_NAME dur_ms=$DUR_MS"
[[ $FLOW_RC -eq 0 && $CUA_RC -eq 0 && $POST_FOCUS_OK -eq 1 ]]
