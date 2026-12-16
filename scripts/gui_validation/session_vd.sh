#!/bin/zsh
# Manage ONE session-scoped virtual display reused across single or dual launches.
# Creates before app launch, verifies full containment of all test windows, and
# removes only the owned display after test processes exit.
#
# Usage:
#   session_vd.sh create <state.json> [--session <name>] [--width <w>] [--height <h>] [--timeline <jsonl>]
#   session_vd.sh verify <state.json> --pid <pid> [--move] [--timeline <jsonl>] [--phase <p>]
#   session_vd.sh status <state.json>
#   session_vd.sh remove <state.json> [--timeline <jsonl>]
set -euo pipefail

HERE="${0:A:h}"
. "$HERE/_safety.sh"
TIMELINE_PY="$HERE/timeline.py"

log_tl() {
  local tl="$1" event="$2"
  shift 2
  [[ -n "$tl" && -f "$TIMELINE_PY" ]] || return 0
  python3 "$TIMELINE_PY" log "$tl" --event "$event" "$@" >/dev/null 2>&1 || true
}

[[ $# -ge 2 ]] || { echo "usage: $0 <create|verify|status|remove> <state.json> [options]" >&2; exit 2; }
CMD="$1"
STATE_FILE="${2:A}"
shift 2

case "$CMD" in
  create)
    SESSION="spinlab-gui-$$"
    WIDTH=1440
    HEIGHT=900
    TL=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --session) SESSION="$2"; shift 2 ;;
        --width) WIDTH="$2"; shift 2 ;;
        --height) HEIGHT="$2"; shift 2 ;;
        --timeline) TL="$2"; shift 2 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
      esac
    done
    gui_val_require_guest_or_host_auth "host virtual display create" || exit 77
    if [[ -f "$STATE_FILE" ]]; then
      echo "refuse: virtual display state file already exists: $STATE_FILE" >&2
      exit 1
    fi
    if [[ "${SPINLAB_GUI_INJECT_VD_FAIL:-0}" == "create" ]]; then
      log_tl "$TL" "vd_create_failed" --phase "session" --ok false --detail "injected_create_failure"
      echo "FAIL: injected virtual display create failure" >&2
      exit 1
    fi
    mkdir -p "$(dirname "$STATE_FILE")"
    CREATE_ARGS=$(SESSION="$SESSION" WIDTH="$WIDTH" HEIGHT="$HEIGHT" python3 -I -c 'import json,os; print(json.dumps({"action":"create","width":int(os.environ["WIDTH"]),"height":int(os.environ["HEIGHT"]),"name":"SpinLabGUI","session":os.environ["SESSION"]}))')
    RAW=$(cua-driver call agent_display "$CREATE_ARGS" 2>&1) || {
      log_tl "$TL" "vd_create_failed" --phase "session" --ok false --detail "$RAW"
      echo "FAIL: agent_display create failed: $RAW" >&2
      exit 1
    }
    STATE_JSON=$(RAW="$RAW" SESSION="$SESSION" OWNER_PID="$$" python3 -I - <<'PY'
import datetime, json, os, sys
d = json.loads(os.environ["RAW"])
did = d.get("display_id")
if did is None or any(k not in d for k in ("x", "y", "width", "height")):
    sys.stderr.write("FAIL: agent_display create missing fields: " + json.dumps(d) + "\n")
    sys.exit(1)
x, y, w, h = int(d["x"]), int(d["y"]), int(d["width"]), int(d["height"])
out = {
    "session": os.environ["SESSION"],
    "display_id": int(did),
    "x": x,
    "y": y,
    "width": w,
    "height": h,
    "bounds": f"{x},{y},{w},{h}",
    "owner_pid": int(os.environ["OWNER_PID"]),
    "created_at": datetime.datetime.now(datetime.timezone.utc).astimezone().isoformat(timespec="milliseconds"),
    "removed": False,
}
print(json.dumps(out, indent=2))
PY
) || {
      log_tl "$TL" "vd_create_failed" --phase "session" --ok false --detail "invalid_create_response"
      exit 1
    }
    print -r -- "$STATE_JSON" > "$STATE_FILE"
    VD_ID=$(print -r -- "$STATE_JSON" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["display_id"])')
    VD_BOUNDS=$(print -r -- "$STATE_JSON" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["bounds"])')
    log_tl "$TL" "vd_created" --phase="session" --display-id="$VD_ID" --bounds="$VD_BOUNDS" --ok=true --detail="session=$SESSION"
    echo "VD_CREATED: display_id=$VD_ID bounds=$VD_BOUNDS session=$SESSION"
    ;;

  status)
    [[ -f "$STATE_FILE" ]] || { echo "FAIL: missing state file $STATE_FILE" >&2; exit 1; }
    SESSION=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["session"])' "$STATE_FILE")
    VD_ID=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["display_id"])' "$STATE_FILE")
    REMOVED=$(python3 -I -c 'import json,sys; print("1" if json.load(open(sys.argv[1])).get("removed") else "0")' "$STATE_FILE")
    if [[ "$REMOVED" == "1" ]]; then
      echo "VD_STATUS: removed display_id=$VD_ID"
      exit 1
    fi
    LIST_RAW=$(cua-driver call agent_display "$(SESSION="$SESSION" python3 -I -c 'import json,os; print(json.dumps({"action":"list","session":os.environ["SESSION"]}))')" 2>&1) || {
      echo "FAIL: agent_display list failed: $LIST_RAW" >&2
      exit 1
    }
    LIST_RAW="$LIST_RAW" VD_ID="$VD_ID" python3 -I - <<'PY'
import json, os, sys
d = json.loads(os.environ["LIST_RAW"])
displays = d.get("displays", [])
target = int(os.environ["VD_ID"])
found = next((x for x in displays if int(x.get("display_id", -1)) == target), None)
if not found:
    sys.stderr.write(f"FAIL: virtual display {target} not present in daemon list\n")
    sys.exit(1)
print(f"VD_ALIVE: display_id={target} bounds={int(found['x'])},{int(found['y'])},{int(found['width'])},{int(found['height'])}")
PY
    ;;

  verify)
    PID=""
    DO_MOVE=0
    TL=""
    PHASE="verify"
    TOLERANCE=0
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --pid) PID="$2"; shift 2 ;;
        --move) DO_MOVE=1; shift ;;
        --timeline) TL="$2"; shift 2 ;;
        --phase) PHASE="$2"; shift 2 ;;
        --tolerance) TOLERANCE="$2"; shift 2 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
      esac
    done
    [[ -n "$PID" ]] || { echo "usage: $0 verify <state.json> --pid <pid> [--move] [--timeline <jsonl>]" >&2; exit 2; }
    [[ -f "$STATE_FILE" ]] || { echo "FAIL: missing state file $STATE_FILE" >&2; exit 1; }
    VD_INFO=$(python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
if d.get("removed"):
    sys.exit(1)
sess = d["session"]
did = d["display_id"]
bounds = ",".join(str(d[k]) for k in ("x", "y", "width", "height"))
print(f"{sess}|{did}|{bounds}")
' "$STATE_FILE") || {
      log_tl "$TL" "vd_verify_failed" --phase "$PHASE" --pid "$PID" --ok false --detail "state_removed_or_invalid"
      echo "FAIL: virtual display state removed or invalid" >&2
      exit 1
    }
    SESSION="${VD_INFO%%|*}"
    REST="${VD_INFO#*|}"
    VD_ID="${REST%%|*}"
    VD_BOUNDS="${REST#*|}"

    if [[ "${SPINLAB_GUI_INJECT_VD_FAIL:-0}" == "verify" || "${SPINLAB_GUI_INJECT_VD_FAIL:-0}" == "1" ]]; then
      log_tl "$TL" "vd_verify_failed" --phase "$PHASE" --pid "$PID" --display-id "$VD_ID" --ok false --detail "injected_verify_failure"
      echo "VD_STATUS: requested=1 created=1 moved=0 verified=0 display_id=$VD_ID display_bounds=$VD_BOUNDS actual_window_bounds=none error=injected_verify_failure"
      exit 1
    fi

    # Confirm the owned virtual display is still alive before inspecting/moving windows.
    "$0" status "$STATE_FILE" >/dev/null || {
      log_tl "$TL" "vd_verify_failed" --phase "$PHASE" --pid "$PID" --display-id "$VD_ID" --ok false --detail "vd_not_alive"
      echo "VD_STATUS: requested=1 created=0 moved=0 verified=0 display_id=$VD_ID display_bounds=$VD_BOUNDS actual_window_bounds=none error=vd_not_alive"
      exit 1
    }

    WIN_RAW=$(cua-driver call list_windows "{\"pid\":$PID,\"session\":\"$SESSION\"}" 2>&1) || {
      log_tl "$TL" "vd_verify_failed" --phase "$PHASE" --pid "$PID" --display-id "$VD_ID" --ok false --detail "list_windows_failed"
      echo "VD_STATUS: requested=1 created=1 moved=0 verified=0 display_id=$VD_ID display_bounds=$VD_BOUNDS actual_window_bounds=none error=list_windows_failed"
      exit 1
    }

    MOVED=0
    if [[ $DO_MOVE -eq 1 ]]; then
      # Record initial window bounds before moving so we know whether the window appeared on the physical display.
      INIT_SUMMARY=$(WIN_RAW="$WIN_RAW" python3 -I -c '
import json, os
d = json.loads(os.environ["WIN_RAW"])
ws = d if isinstance(d, list) else d.get("windows", [])
parts = []
for w in ws:
    b = w.get("bounds") or {}
    wid = w.get("window_id")
    coords = ",".join(str(int(b.get(k, 0))) for k in ("x", "y", "width", "height"))
    parts.append(f"{wid}:{coords}")
print(";".join(parts))
')
      log_tl "$TL" "window_observed_before_move" --phase="$PHASE" --pid="$PID" --display-id="$VD_ID" --bounds="$INIT_SUMMARY"

      # Check if all visible windows are already fully contained on the virtual display; skip redundant move.
      ALREADY_CONTAINED=$(WIN_RAW="$WIN_RAW" VD_BOUNDS="$VD_BOUNDS" TOL="$TOLERANCE" python3 -I - <<'PY'
import json, os, sys
d = json.loads(os.environ["WIN_RAW"])
ws = d if isinstance(d, list) else d.get("windows", [])
dx, dy, dw, dh = [float(v) for v in os.environ["VD_BOUNDS"].split(",")]
tol = float(os.environ["TOL"])
visible = [w for w in ws if w.get("is_on_screen", True) and w.get("bounds")]
if not visible:
    print("0")
    sys.exit(0)
for w in visible:
    b = w["bounds"]
    wx, wy, ww, wh = float(b["x"]), float(b["y"]), float(b["width"]), float(b["height"])
    if not (wx >= dx - tol and wy >= dy - tol and (wx + ww) <= (dx + dw + tol) and (wy + wh) <= (dy + dh + tol)):
        print("0")
        sys.exit(0)
print("1")
PY
)
      if [[ "$ALREADY_CONTAINED" == "1" ]]; then
        MOVED=0
      else
        WIN_IDS=$(WIN_RAW="$WIN_RAW" python3 -I -c '
import json, os
d = json.loads(os.environ["WIN_RAW"])
ws = d if isinstance(d, list) else d.get("windows", [])
for w in ws:
    wid = w.get("window_id")
    if wid is not None:
        print(wid)
')
        if [[ -z "$WIN_IDS" ]]; then
          log_tl "$TL" "vd_verify_failed" --phase="$PHASE" --pid="$PID" --display-id="$VD_ID" --ok=false --detail="no_windows_to_move"
          echo "VD_STATUS: requested=1 created=1 moved=0 verified=0 display_id=$VD_ID display_bounds=$VD_BOUNDS actual_window_bounds=none error=window_not_found"
          exit 1
        fi
        for WID in ${(f)WIN_IDS}; do
          MOVE_ARGS=$(PID="$PID" WIN_ID="$WID" BOUNDS="$VD_BOUNDS" SESSION="$SESSION" python3 -I -c '
import json, os
x, y, w, h = [int(v) for v in os.environ["BOUNDS"].split(",")]
print(json.dumps({
    "pid": int(os.environ["PID"]),
    "window_id": int(os.environ["WIN_ID"]),
    "x": x, "y": y, "width": min(w, 1440), "height": min(h, 900),
    "session": os.environ["SESSION"],
}))')
          cua-driver call set_window_frame "$MOVE_ARGS" >/dev/null 2>&1 || {
            log_tl "$TL" "vd_move_failed" --phase="$PHASE" --pid="$PID" --display-id="$VD_ID" --ok=false --detail="window_id=$WID"
            echo "VD_STATUS: requested=1 created=1 moved=0 verified=0 display_id=$VD_ID display_bounds=$VD_BOUNDS actual_window_bounds=none error=move_failed_window_$WID"
            exit 1
          }
          MOVED=1
        done
        log_tl "$TL" "window_moved" --phase="$PHASE" --pid="$PID" --display-id="$VD_ID" --ok=true
        WIN_RAW=$(cua-driver call list_windows "{\"pid\":$PID,\"session\":\"$SESSION\"}" 2>&1) || {
          log_tl "$TL" "vd_verify_failed" --phase="$PHASE" --pid="$PID" --display-id="$VD_ID" --ok=false --detail="verify_list_windows_failed"
          echo "VD_STATUS: requested=1 created=1 moved=$MOVED verified=0 display_id=$VD_ID display_bounds=$VD_BOUNDS actual_window_bounds=none error=verify_list_windows_failed"
          exit 1
        }
      fi
    fi

    # Verify FULL containment (all 4 edges) of EVERY visible/on-screen window of this PID.
    CHECK_OUT=$(WIN_RAW="$WIN_RAW" VD_BOUNDS="$VD_BOUNDS" TOL="$TOLERANCE" python3 -I - <<'PY'
import json, os, sys
d = json.loads(os.environ["WIN_RAW"])
ws = d if isinstance(d, list) else d.get("windows", [])
dx, dy, dw, dh = [float(v) for v in os.environ["VD_BOUNDS"].split(",")]
tol = float(os.environ["TOL"])
visible = [w for w in ws if w.get("is_on_screen", True) and w.get("bounds")]
if not visible:
    print("FAIL|none|no_visible_windows")
    sys.exit(1)
bounds_desc = []
outside = []
for w in visible:
    b = w["bounds"]
    wx, wy, ww, wh = float(b["x"]), float(b["y"]), float(b["width"]), float(b["height"])
    desc = f"{w.get('window_id')}:{int(wx)},{int(wy)},{int(ww)},{int(wh)}"
    bounds_desc.append(desc)
    ok = (
        wx >= dx - tol
        and wy >= dy - tol
        and (wx + ww) <= (dx + dw + tol)
        and (wy + wh) <= (dy + dh + tol)
    )
    if not ok:
        outside.append(desc)
if outside:
    print(f"FAIL|{';'.join(bounds_desc)}|window_outside_virtual_display:{';'.join(outside)}")
    sys.exit(1)
print(f"OK|{';'.join(bounds_desc)}|")
PY
) || true
    V_STATUS="${CHECK_OUT%%|*}"
    V_REST="${CHECK_OUT#*|}"
    V_BOUNDS="${V_REST%%|*}"
    V_ERR="${V_REST#*|}"
    if [[ "$V_STATUS" == "OK" ]]; then
      log_tl "$TL" "vd_verified" --phase="$PHASE" --pid="$PID" --display-id="$VD_ID" --bounds="$V_BOUNDS" --ok=true
      echo "VD_STATUS: requested=1 created=1 moved=$MOVED verified=1 display_id=$VD_ID display_bounds=$VD_BOUNDS actual_window_bounds=$V_BOUNDS"
      exit 0
    else
      log_tl "$TL" "vd_verify_failed" --phase="$PHASE" --pid="$PID" --display-id="$VD_ID" --bounds="$V_BOUNDS" --ok=false --detail="$V_ERR"
      echo "VD_STATUS: requested=1 created=1 moved=$MOVED verified=0 display_id=$VD_ID display_bounds=$VD_BOUNDS actual_window_bounds=$V_BOUNDS error=$V_ERR"
      exit 1
    fi
    ;;

  remove)
    TL=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --timeline) TL="$2"; shift 2 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
      esac
    done
    [[ -f "$STATE_FILE" ]] || { echo "VD_REMOVE: no state file ($STATE_FILE)"; exit 0; }
    VD_INFO=$(python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
sess = d["session"]
did = d["display_id"]
rem = "1" if d.get("removed") else "0"
print(f"{sess}|{did}|{rem}")
' "$STATE_FILE") || { echo "FAIL: invalid state file $STATE_FILE" >&2; exit 1; }
    SESSION="${VD_INFO%%|*}"
    REST="${VD_INFO#*|}"
    VD_ID="${REST%%|*}"
    ALREADY="${REST#*|}"
    if [[ "$ALREADY" == "1" ]]; then
      echo "VD_REMOVE: already removed display_id=$VD_ID"
      exit 0
    fi
    RM_ARGS=$(VD_ID="$VD_ID" SESSION="$SESSION" python3 -I -c 'import json,os; print(json.dumps({"action":"remove","display_id":int(os.environ["VD_ID"]),"session":os.environ["SESSION"]}))')
    RAW=$(cua-driver call agent_display "$RM_ARGS" 2>&1) || {
      log_tl "$TL" "vd_remove_failed" --phase "session" --display-id "$VD_ID" --ok false --detail "$RAW"
      echo "WARN: agent_display remove failed for display_id=$VD_ID: $RAW" >&2
      exit 1
    }
    python3 -I -c '
import datetime, json, sys
p = sys.argv[1]
d = json.load(open(p))
d["removed"] = True
d["removed_at"] = datetime.datetime.now(datetime.timezone.utc).astimezone().isoformat(timespec="milliseconds")
with open(p, "w", encoding="utf-8") as f:
    json.dump(d, f, indent=2)
' "$STATE_FILE"
    log_tl "$TL" "vd_removed" --phase="session" --display-id="$VD_ID" --ok=true
    echo "VD_REMOVED: display_id=$VD_ID"
    ;;

  run)
    # Creator-owned task-scoped VD wrapper: creates once, exports SPINLAB_GUI_VD_STATE,
    # runs <cmd...> (which may invoke multiple independent run_session.sh calls), and
    # ALWAYS removes the created VD on normal exit, failure, INT, or TERM.
    SESSION="spinlab-task-$$"
    WIDTH=1440
    HEIGHT=900
    TL=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --session) SESSION="$2"; shift 2 ;;
        --width) WIDTH="$2"; shift 2 ;;
        --height) HEIGHT="$2"; shift 2 ;;
        --timeline) TL="$2"; shift 2 ;;
        --) shift; break ;;
        *) echo "unknown option before '--': $1" >&2; exit 2 ;;
      esac
    done
    [[ $# -ge 1 ]] || { echo "usage: $0 run <state.json> [--session <name>] [--timeline <jsonl>] -- <cmd...>" >&2; exit 2; }
    CREATE_ARGS=("$STATE_FILE" --session "$SESSION" --width "$WIDTH" --height "$HEIGHT")
    [[ -n "$TL" ]] && CREATE_ARGS+=(--timeline "$TL")
    "$0" create "${CREATE_ARGS[@]}"
    CLEANED=0
    RM_RC=0
    cleanup_task_vd() {
      [[ $CLEANED -eq 1 ]] && return 0
      CLEANED=1
      trap - INT TERM
      set +e
      local rm_args=("$STATE_FILE")
      [[ -n "$TL" ]] && rm_args+=(--timeline "$TL")
      "$HERE/session_vd.sh" remove "${rm_args[@]}" || RM_RC=$?
    }
    trap 'cleanup_task_vd; exit 130' INT
    trap 'cleanup_task_vd; exit 143' TERM
    CMD_RC=0
    SPINLAB_GUI_VD_STATE="$STATE_FILE" "$@" || CMD_RC=$?
    cleanup_task_vd
    if [[ $CMD_RC -ne 0 ]]; then
      exit "$CMD_RC"
    fi
    if [[ $RM_RC -ne 0 ]]; then
      echo "FAIL: task virtual display removal failed (display may still be active): $STATE_FILE" >&2
      exit "$RM_RC"
    fi
    exit 0
    ;;

  *)
    echo "usage: $0 <create|verify|status|remove|run> <state.json> [options]" >&2
    exit 2
    ;;
esac
