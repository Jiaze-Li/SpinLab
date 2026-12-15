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
VD_ID=""
VD_BOUNDS=""
cleanup_vd() {
  if [[ -n "$VD_ID" ]]; then
    cua-driver call agent_display "{\"action\":\"remove\",\"display_id\":$VD_ID,\"session\":\"spinlab-gui\"}" >/dev/null 2>&1 || true
  fi
}
trap cleanup_vd EXIT
if [[ "$VD_ENABLED" == "1" ]]; then
  [[ -f "$ACTION_LOG" ]] && print -r -- "agent_display:create" >> "$ACTION_LOG"
  VD_RAW=$(cua-driver call agent_display '{"action":"create","width":1440,"height":900,"name":"SpinLabGUI","session":"spinlab-gui"}' 2>/dev/null || true)
  VD_ID=$(print -r -- "$VD_RAW" | python3 -I -c 'import json,sys; d=json.loads(sys.stdin.read() or "{}"); print(d.get("display_id",""))' 2>/dev/null || true)
  VD_BOUNDS=$(print -r -- "$VD_RAW" | python3 -I -c 'import json,sys; d=json.loads(sys.stdin.read() or "{}"); print(f"{int(d[\"x\"])},{int(d[\"y\"])},{int(d[\"width\"])},{int(d[\"height\"])}" if "x" in d else "")' 2>/dev/null || true)
  if [[ -n "$VD_ID" && -n "$VD_BOUNDS" ]]; then
    print -r -- "agent_display:move_window" >> "$ACTION_LOG"
    WIN_ID=$(cua-driver call list_windows "{\"pid\":$PID,\"session\":\"spinlab-gui\"}" 2>/dev/null | python3 -I -c '
import json,sys
d=json.loads(sys.stdin.read() or "{}")
ws=d if isinstance(d,list) else d.get("windows",[])
w=next((x for x in ws if x.get("title")=="SpinLabGUITest"), ws[0] if ws else None)
print(w.get("window_id","") if w else "")' 2>/dev/null || true)
    if [[ -n "$WIN_ID" ]]; then
      MOVE_ARGS=$(PID="$PID" WIN_ID="$WIN_ID" BOUNDS="$VD_BOUNDS" python3 -I -c '
import json,os
x,y,w,h=[int(v) for v in os.environ["BOUNDS"].split(",")]
print(json.dumps({"pid":int(os.environ["PID"]),"window_id":int(os.environ["WIN_ID"]),"x":x,"y":y,"width":min(w,1440),"height":min(h,900),"session":"spinlab-gui"}))')
      VD_MOVE_RES=$(cua-driver call set_window_frame "$MOVE_ARGS" 2>&1 || true)
      print -r -- "agent_display:move_result" >> "$ACTION_LOG"
    fi
  fi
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
print -r -- "$RAW" | METRICS_FILE="$METRICS_FILE" FLOW_NAME="$FLOW_NAME" DUR_MS="$DUR_MS" CUA_RC="$CUA_RC" RETRY_ATTEMPT="$RETRY_ATTEMPT" MODEL_NAME="$MODEL_NAME" VD_ENABLED="$VD_ENABLED" VD_ID="$VD_ID" python3 -I -c '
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
        "virtual_display": e["VD_ENABLED"]=="1",
        "virtual_display_id": e["VD_ID"] or None,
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
