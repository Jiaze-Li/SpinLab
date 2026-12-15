#!/bin/zsh
# Start ONE isolated test instance in the background and write a run record that binds
# bundle path, fixture, pid and process start time. Takes the single-controller lock so
# two agents never drive/stop each other's test instance.
# Optional env:
#   SPINLAB_GUI_VD_STATE=<vd_state.json>  verify pre-created session VD before launch, move & verify window after launch
#   SPINLAB_GUI_TIMELINE=<timeline.jsonl> record unified lifecycle events
#   SPINLAB_GUI_PHASE=<label>             label for timeline events (default: launch)
# Usage: launch.sh <SpinLabGUITest.app> <fixture-dir> <run.json>   (prints the pid)
set -euo pipefail
[[ $# -eq 3 ]] || { echo "usage: $0 <app> <fixture-dir> <run.json>" >&2; exit 2; }
APP="${1:A}"; FX="${2:A}"; RUN="${3:A}"
HERE="${0:A:h}"
TIMELINE_PY="$HERE/timeline.py"
VD_STATE="${SPINLAB_GUI_VD_STATE:-}"
TL="${SPINLAB_GUI_TIMELINE:-}"
PHASE="${SPINLAB_GUI_PHASE:-launch}"

log_tl() {
  local event="$1"
  shift
  [[ -n "$TL" && -f "$TIMELINE_PY" ]] || return 0
  python3 "$TIMELINE_PY" log "$TL" --event "$event" --phase "$PHASE" "$@" >/dev/null 2>&1 || true
}

LOCK="$HOME/Library/Caches/spinlab-gui-validation.lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  echo "refuse: GUI lock exists ($(cat "$LOCK/run" 2>/dev/null || echo 'owner unknown')). Never reclaimed automatically; if you have confirmed no GUI run is active, remove it yourself: rm -rf '$LOCK'" >&2; exit 1
fi
print -r -- "$RUN" > "$LOCK/run"
MON_PID=""
LAUNCHED_PID=""
LAUNCHED_START=""
kill_verified_pid() {
  local pid="$1" expected_start="$2" expected_exe="$3"
  [[ -n "$pid" && -n "$expected_start" ]] || return 0
  kill -0 "$pid" 2>/dev/null || return 0
  local cur_start cur_exe
  cur_start=$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/^ *//' || true)
  cur_exe=$(ps -o comm= -p "$pid" 2>/dev/null || true)
  if [[ "$cur_start" == "$expected_start" && "$cur_exe" == "$expected_exe" ]]; then
    kill "$pid" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6; do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
  else
    echo "WARN: skipped kill for pid $pid (identity mismatch: start='$cur_start' exe='$cur_exe')" >&2
  fi
}
fail() {
  if [[ -n "$LAUNCHED_PID" ]]; then
    kill_verified_pid "$LAUNCHED_PID" "$LAUNCHED_START" "$APP/Contents/MacOS/SpinLabGUITest"
  fi
  if [[ -n "$MON_PID" ]] && kill -0 "$MON_PID" 2>/dev/null; then
    kill -TERM "$MON_PID" >/dev/null 2>&1 || true
  fi
  rm -rf "$LOCK"
  log_tl "launch_failed" --ok=false --detail="$1"
  echo "$1" >&2
  exit 1
}

[[ -x "$APP/Contents/MacOS/SpinLabGUITest" ]] || fail "no test bundle at $APP"
for r in config library; do [[ -f "$FX/$r/.spinlab-isolated-test-root" ]] || fail "fixture marker missing: $FX/$r"; done
cua-driver permissions status --json | python3 -I -c 'import json,sys;d=json.load(sys.stdin);sys.exit(0 if d.get("accessibility") and d.get("screen_recording") else 1)' || fail "Cua permissions missing"

# If session-scoped virtual display is requested, confirm it is alive BEFORE launching the app.
if [[ -n "$VD_STATE" ]]; then
  "$HERE/session_vd.sh" status "$VD_STATE" >/dev/null || fail "session virtual display not ready before launch: $VD_STATE"
  log_tl "vd_ready_before_launch" --ok true
fi

PREF="$HOME/Library/Preferences/com.spinlab.guitest.plist"
PREF_PRE=false; [[ -e "$PREF" ]] && PREF_PRE=true
BASE="${RUN%.json}"
ACTION_LOG="${BASE}.action.log"
FOCUS_JSON="${BASE}.focus.json"
FOCUS_PID_FILE="${BASE}.focus.pid"
FOCUS_ABORT_FILE="${BASE}.focus.abort"
TARGET_PID_FILE="${BASE}.pid"
rm -f "$FOCUS_ABORT_FILE"
: > "$ACTION_LOG"
print -r -- "launch_app" > "$ACTION_LOG"
[[ -f "$HERE/focus_monitor.py" ]] || fail "focus_monitor.py missing"

MON_ARGS=(--out "$FOCUS_JSON" --bundle-id "com.spinlab.guitest" --pid-file "$TARGET_PID_FILE" --action-log "$ACTION_LOG" --abort-file "$FOCUS_ABORT_FILE")
[[ -n "$TL" ]] && MON_ARGS+=(--timeline "$TL")
[[ "${SPINLAB_GUI_INJECT_PREEMPTION:-0}" == "1" ]] && MON_ARGS+=(--inject-preemption)

python3 "$HERE/focus_monitor.py" "${MON_ARGS[@]}" >/dev/null 2>"${BASE}.focus.err" &
MON_PID=$!
print -r -- "$MON_PID" > "$FOCUS_PID_FILE"
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  [[ -f "$FOCUS_JSON" ]] && break
  kill -0 "$MON_PID" 2>/dev/null || break
  sleep 0.1
done
kill -0 "$MON_PID" 2>/dev/null || fail "focus_monitor failed to start: $(cat "${BASE}.focus.err" 2>/dev/null || echo 'no stderr')"
[[ -f "$FOCUS_JSON" ]] || fail "focus_monitor did not write initial summary"

ARGS=$(APP="$APP" FX="$FX" python3 -I -c 'import json,os;print(json.dumps({"name":os.environ["APP"],"creates_new_application_instance":True,"additional_arguments":["--spinlab-isolated-config",os.environ["FX"]+"/config","--spinlab-isolated-library",os.environ["FX"]+"/library"]}))')
PID=$(cua-driver call launch_app "$ARGS" | python3 -I -c 'import json,sys;print(json.load(sys.stdin)["pid"])') || fail "launch failed"
LAUNCHED_PID="$PID"
print -r -- "$PID" > "$TARGET_PID_FILE"
START=$(ps -o lstart= -p "$PID" | sed 's/^ *//')
LAUNCHED_START="$START"
kill -0 "$MON_PID" 2>/dev/null || fail "focus_monitor exited prematurely after launch"
[[ -n "$START" ]] || fail "pid $PID not running after launch"
log_tl "app_launched" --pid "$PID" --ok true

# If session-scoped virtual display is active, move and verify the initial window as soon as it appears.
if [[ -n "$VD_STATE" ]]; then
  VD_OK=0
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    if "$HERE/session_vd.sh" verify "$VD_STATE" --pid "$PID" --move --timeline "$TL" --phase "$PHASE" >/dev/null 2>&1; then
      VD_OK=1
      break
    fi
    if [[ "${SPINLAB_GUI_INJECT_VD_FAIL:-0}" != "0" ]]; then
      break
    fi
    sleep 0.25
  done
  if [[ $VD_OK -ne 1 ]]; then
    # Record final verification output for diagnosis (fail-closed: keep run.json absent, stop app/monitor).
    VD_MSG=$("$HERE/session_vd.sh" verify "$VD_STATE" --pid "$PID" --move --timeline "$TL" --phase "$PHASE" 2>&1 || true)
    fail "virtual display placement verification failed after launch: $VD_MSG"
  fi
fi

PID="$PID" START="$START" APP="$APP" FX="$FX" PREF_PRE="$PREF_PRE" ACTION_LOG="$ACTION_LOG" FOCUS_JSON="$FOCUS_JSON" FOCUS_PID_FILE="$FOCUS_PID_FILE" FOCUS_ABORT_FILE="$FOCUS_ABORT_FILE" TARGET_PID_FILE="$TARGET_PID_FILE" VD_STATE="$VD_STATE" TL="$TL" PHASE="$PHASE" python3 -I -c 'import json,os;e=os.environ;print(json.dumps({"pid":int(e["PID"]),"start":e["START"],"app":e["APP"],"fixture":e["FX"],"prefs_preexisting":e["PREF_PRE"]=="true","action_log":e["ACTION_LOG"],"focus_json":e["FOCUS_JSON"],"focus_pid_file":e["FOCUS_PID_FILE"],"focus_abort_file":e["FOCUS_ABORT_FILE"],"target_pid_file":e["TARGET_PID_FILE"],"vd_state":e["VD_STATE"] or None,"timeline":e["TL"] or None,"phase":e["PHASE"]},indent=1))' > "$RUN"
echo "$PID"
