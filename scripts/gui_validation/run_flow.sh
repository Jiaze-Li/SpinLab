#!/bin/zsh
# Run a cua run_script flow against this run's verified test instance (single session, bounded).
# Usage: [SPINLAB_GUI_SHOTS_DIR=<dir>] run_flow.sh <run.json> <flow.js>   (run record from launch.sh; pid, start time,
# bundle and fixture must match and the run must hold the GUI lock.)
set -euo pipefail
[[ $# -eq 2 ]] || { echo "usage: $0 <run.json> <flow.js>" >&2; exit 2; }
. "${0:A:h}/_verify_run.sh"; FLOW="$2"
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
METRICS_FILE="${SPINLAB_GUI_METRICS_FILE:-${BASE}.metrics.jsonl}"
RETRY_ATTEMPT="${SPINLAB_GUI_RETRY_ATTEMPT:-0}"
MODEL_NAME="${SPINLAB_GUI_MODEL:-}"
FLOW_NAME="$(basename "$FLOW")"
VD_ENABLED="${SPINLAB_GUI_VIRTUAL_DISPLAY:-0}"
VD_REQUESTED=0
VD_CREATED=0
VD_MOVED=0
VD_VERIFIED=0
VD_ID=""
VD_BOUNDS=""
VD_ACTUAL_BOUNDS=""
VD_ERROR=""
cleanup_vd() {
  if [[ -n "$VD_ID" ]]; then
    cua-driver call agent_display "{\"action\":\"remove\",\"display_id\":$VD_ID,\"session\":\"spinlab-gui\"}" >/dev/null 2>&1 || true
  fi
}
trap cleanup_vd EXIT
if [[ "$VD_ENABLED" == "1" ]]; then
  VD_REQUESTED=1
  [[ -f "$ACTION_LOG" ]] && print -r -- "agent_display:create" >> "$ACTION_LOG"
  VD_RAW=""
  if VD_RAW=$(cua-driver call agent_display '{"action":"create","width":1440,"height":900,"name":"SpinLabGUI","session":"spinlab-gui"}' 2>&1); then
    VD_PARSE=$(print -r -- "$VD_RAW" | python3 -I -c '
import json, sys
d = json.loads(sys.stdin.read())
did = d.get("display_id")
if did is None or "x" not in d or "y" not in d or "width" not in d or "height" not in d:
    print("ERR:missing_fields:" + json.dumps(d))
    sys.exit(1)
x, y, w, h = int(d["x"]), int(d["y"]), int(d["width"]), int(d["height"])
print(f"{did}|{x},{y},{w},{h}")
' 2>&1) || { VD_ERROR="create_parse_failed:${VD_PARSE}"; VD_PARSE=""; }
    if [[ -n "$VD_PARSE" ]]; then
      VD_ID="${VD_PARSE%%|*}"
      VD_BOUNDS="${VD_PARSE#*|}"
      VD_CREATED=1
    fi
  else
    VD_ERROR="create_failed:${VD_RAW}"
  fi

  if [[ $VD_CREATED -eq 1 ]]; then
    [[ -f "$ACTION_LOG" ]] && print -r -- "agent_display:move_window" >> "$ACTION_LOG"
    WIN_RAW=""
    if WIN_RAW=$(cua-driver call list_windows "{\"pid\":$PID,\"session\":\"spinlab-gui\"}" 2>&1); then
      WIN_ID=$(print -r -- "$WIN_RAW" | python3 -I -c '
import json, sys
d = json.loads(sys.stdin.read())
ws = d if isinstance(d, list) else d.get("windows", [])
w = next((x for x in ws if x.get("title") == "SpinLabGUITest"), ws[0] if ws else None)
print(w.get("window_id", "") if w else "")
' 2>&1) || { VD_ERROR="list_windows_parse_failed:${WIN_ID}"; WIN_ID=""; }
    else
      VD_ERROR="list_windows_failed:${WIN_RAW}"
      WIN_ID=""
    fi

    if [[ -n "$WIN_ID" ]]; then
      MOVE_ARGS=$(PID="$PID" WIN_ID="$WIN_ID" BOUNDS="$VD_BOUNDS" python3 -I -c '
import json, os
x, y, w, h = [int(v) for v in os.environ["BOUNDS"].split(",")]
print(json.dumps({
    "pid": int(os.environ["PID"]),
    "window_id": int(os.environ["WIN_ID"]),
    "x": x, "y": y, "width": min(w, 1440), "height": min(h, 900),
    "session": "spinlab-gui"
}))')
      if VD_MOVE_RAW=$(cua-driver call set_window_frame "$MOVE_ARGS" 2>&1); then
        VD_MOVED=1
        [[ -f "$ACTION_LOG" ]] && print -r -- "agent_display:verify_window" >> "$ACTION_LOG"
        if VERIFY_RAW=$(cua-driver call list_windows "{\"pid\":$PID,\"session\":\"spinlab-gui\"}" 2>&1); then
          VERIFY_RES=$(print -r -- "$VERIFY_RAW" | WIN_ID="$WIN_ID" VD_BOUNDS="$VD_BOUNDS" python3 -I -c '
import json, os, sys
d = json.loads(sys.stdin.read())
ws = d if isinstance(d, list) else d.get("windows", [])
target_id = int(os.environ["WIN_ID"])
w = next((x for x in ws if x.get("window_id") == target_id), None)
if not w or "bounds" not in w:
    print("FAIL||window_missing_on_readback")
    sys.exit(1)
b = w["bounds"]
wx, wy, ww, wh = float(b["x"]), float(b["y"]), float(b["width"]), float(b["height"])
dx, dy, dw, dh = [float(v) for v in os.environ["VD_BOUNDS"].split(",")]
cx, cy = wx + ww / 2.0, wy + wh / 2.0
inside = (dx <= cx < dx + dw) and (dy <= cy < dy + dh)
actual = f"{int(wx)},{int(wy)},{int(ww)},{int(wh)}"
if inside:
    print(f"OK|{actual}|")
else:
    print(f"FAIL|{actual}|window_center_outside_virtual_display")
    sys.exit(1)
' 2>&1) || true
          V_STATUS="${VERIFY_RES%%|*}"
          V_REST="${VERIFY_RES#*|}"
          VD_ACTUAL_BOUNDS="${V_REST%%|*}"
          V_ERR="${V_REST#*|}"
          if [[ "$V_STATUS" == "OK" ]]; then
            VD_VERIFIED=1
          else
            VD_ERROR="verify_failed:${V_ERR:-$VERIFY_RES}"
          fi
        else
          VD_ERROR="verify_list_windows_failed:${VERIFY_RAW}"
        fi
      else
        VD_ERROR="move_failed:${VD_MOVE_RAW}"
      fi
    elif [[ -z "$VD_ERROR" ]]; then
      VD_ERROR="window_not_found"
    fi
  fi
  echo "VD_STATUS: requested=$VD_REQUESTED created=$VD_CREATED moved=$VD_MOVED verified=$VD_VERIFIED display_id=${VD_ID:-none} display_bounds=${VD_BOUNDS:-none} actual_window_bounds=${VD_ACTUAL_BOUNDS:-none}${VD_ERROR:+ error=$VD_ERROR}"
fi
[[ -f "$ACTION_LOG" ]] && print -r -- "flow:${FLOW_NAME}" >> "$ACTION_LOG"
ARGS=$(PID="$PID" FLOW="$FLOW" SHOTS="$SHOTS" ACTION_LOG="$ACTION_LOG" python3 -I -c 'import json,os;print(json.dumps({"timeout_ms":120000,"max_calls":500,"script":open(os.environ["FLOW"]).read().replace("__PID__",os.environ["PID"]).replace("__SHOTS_DIR__",os.environ["SHOTS"]).replace("__ACTION_LOG__",os.environ["ACTION_LOG"])}))')
START_MS=$(python3 -I -c 'import time; print(int(time.time()*1000))')
CUA_RC=0
RAW=$(perl -e 'alarm 180; exec @ARGV' cua-driver call run_script "$ARGS") || CUA_RC=$?
END_MS=$(python3 -I -c 'import time; print(int(time.time()*1000))')
DUR_MS=$((END_MS - START_MS))
# drop the inline screenshot/call log; print only the script result, record metrics, fail unless it says pass
FLOW_RC=0
print -r -- "$RAW" | METRICS_FILE="$METRICS_FILE" FLOW_NAME="$FLOW_NAME" DUR_MS="$DUR_MS" CUA_RC="$CUA_RC" RETRY_ATTEMPT="$RETRY_ATTEMPT" MODEL_NAME="$MODEL_NAME" VD_REQUESTED="$VD_REQUESTED" VD_CREATED="$VD_CREATED" VD_MOVED="$VD_MOVED" VD_VERIFIED="$VD_VERIFIED" VD_ID="$VD_ID" VD_BOUNDS="$VD_BOUNDS" VD_ACTUAL_BOUNDS="$VD_ACTUAL_BOUNDS" VD_ERROR="$VD_ERROR" python3 -I -c '
import json,os,sys,datetime
raw=sys.stdin.read()
e=os.environ
ts=datetime.datetime.now(datetime.timezone.utc).astimezone().isoformat(timespec="seconds")
def record(ok, reason, flow_metrics=None):
    rec={
        "timestamp": ts,
        "flow": e["FLOW_NAME"],
        "duration_ms": int(e["DUR_MS"]),
        "ok": ok,
        "cua_exit_code": int(e["CUA_RC"]),
        "retry_attempt": int(e["RETRY_ATTEMPT"]),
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
for k in ("screenshot_png_b64","calls"): d.pop(k,None)
print(json.dumps(d,indent=1,ensure_ascii=False))
r=d.get("value")
passed=bool(d.get("ok") and isinstance(r,dict) and r.get("pass") is True)
reason=None if passed else (d.get("error") or (r.get("error") if isinstance(r,dict) else None) or "flow_did_not_pass")
fm=r.get("metrics") if isinstance(r,dict) else None
record(passed, reason, fm)
sys.exit(0 if passed else 1)' || FLOW_RC=$?
[[ $FLOW_RC -eq 0 && $CUA_RC -eq 0 ]]
