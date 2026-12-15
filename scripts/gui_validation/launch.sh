#!/bin/zsh
# Start ONE isolated test instance in the background and write a run record that binds
# bundle path, fixture, pid and process start time. Takes the single-controller lock so
# two agents never drive/stop each other's test instance.
# Usage: launch.sh <SpinLabGUITest.app> <fixture-dir> <run.json>   (prints the pid)
set -euo pipefail
[[ $# -eq 3 ]] || { echo "usage: $0 <app> <fixture-dir> <run.json>" >&2; exit 2; }
APP="${1:A}"; FX="${2:A}"; RUN="${3:A}"
LOCK="$HOME/Library/Caches/spinlab-gui-validation.lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  echo "refuse: GUI lock exists ($(cat "$LOCK/run" 2>/dev/null || echo 'owner unknown')). Never reclaimed automatically; if you have confirmed no GUI run is active, remove it yourself: rm -rf '$LOCK'" >&2; exit 1
fi
print -r -- "$RUN" > "$LOCK/run"
fail() { rm -rf "$LOCK"; echo "$1" >&2; exit 1; }
[[ -x "$APP/Contents/MacOS/SpinLabGUITest" ]] || fail "no test bundle at $APP"
for r in config library; do [[ -f "$FX/$r/.spinlab-isolated-test-root" ]] || fail "fixture marker missing: $FX/$r"; done
cua-driver permissions status --json | python3 -I -c 'import json,sys;d=json.load(sys.stdin);sys.exit(0 if d.get("accessibility") and d.get("screen_recording") else 1)' || fail "Cua permissions missing"
PREF="$HOME/Library/Preferences/com.spinlab.guitest.plist"
PREF_PRE=false; [[ -e "$PREF" ]] && PREF_PRE=true
BASE="${RUN%.json}"
ACTION_LOG="${BASE}.action.log"
FOCUS_JSON="${BASE}.focus.json"
FOCUS_PID_FILE="${BASE}.focus.pid"
TARGET_PID_FILE="${BASE}.pid"
: > "$ACTION_LOG"
print -r -- "launch_app" > "$ACTION_LOG"
HERE="${0:A:h}"
[[ -f "$HERE/focus_monitor.py" ]] || fail "focus_monitor.py missing"
python3 "$HERE/focus_monitor.py" --out "$FOCUS_JSON" --bundle-id "com.spinlab.guitest" --pid-file "$TARGET_PID_FILE" --action-log "$ACTION_LOG" >/dev/null 2>"${BASE}.focus.err" &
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
print -r -- "$PID" > "$TARGET_PID_FILE"
kill -0 "$MON_PID" 2>/dev/null || fail "focus_monitor exited prematurely after launch"
START=$(ps -o lstart= -p "$PID" | sed 's/^ *//')
[[ -n "$START" ]] || fail "pid $PID not running after launch"
PID="$PID" START="$START" APP="$APP" FX="$FX" PREF_PRE="$PREF_PRE" ACTION_LOG="$ACTION_LOG" FOCUS_JSON="$FOCUS_JSON" FOCUS_PID_FILE="$FOCUS_PID_FILE" TARGET_PID_FILE="$TARGET_PID_FILE" python3 -I -c 'import json,os;e=os.environ;print(json.dumps({"pid":int(e["PID"]),"start":e["START"],"app":e["APP"],"fixture":e["FX"],"prefs_preexisting":e["PREF_PRE"]=="true","action_log":e["ACTION_LOG"],"focus_json":e["FOCUS_JSON"],"focus_pid_file":e["FOCUS_PID_FILE"],"target_pid_file":e["TARGET_PID_FILE"]},indent=1))' > "$RUN"
echo "$PID"
