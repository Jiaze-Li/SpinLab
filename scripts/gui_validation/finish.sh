#!/bin/zsh
# End of a GUI run: stop ONLY this run's verified test process (pid + start time + bundle +
# fixture must match the run record), remove the test prefs plist only if this run created it,
# release the GUI lock, then re-fingerprint production data by content and fail on any change
# or any unreadable file.
# Usage: finish.sh <run.json> <prod_before.txt>
set -uo pipefail
[[ $# -eq 2 ]] || { echo "usage: $0 <run.json> <prod_before.txt>" >&2; exit 2; }
HERE="${0:A:h}"; . "$HERE/_verify_run.sh"; BEFORE="$2"; RUN="${1:A}"
LOCK="$HOME/Library/Caches/spinlab-gui-validation.lock"
[[ "$(cat "$LOCK/run" 2>/dev/null)" == "$RUN" ]] || { echo "refuse: this run does not hold the GUI lock; nothing cleaned" >&2; exit 1; }
verify_run "$RUN" || exit 1
if [[ $RUN_ALIVE == 1 ]]; then
  kill "$PID"; for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$PID" 2>/dev/null || break; sleep 0.5; done
  kill -0 "$PID" 2>/dev/null && { echo "FAIL: pid $PID still running (lock kept)" >&2; exit 1; }
fi
BASE="${RUN%.json}"
FOCUS_PID_FILE="${BASE}.focus.pid"
FOCUS_JSON="${BASE}.focus.json"
FOCUS_RC=0
FOCUS_ALIVE_BEFORE_STOP=0
if [[ -f "$FOCUS_PID_FILE" ]]; then
  MON_PID=$(cat "$FOCUS_PID_FILE" 2>/dev/null || true)
  if [[ -n "$MON_PID" ]] && kill -0 "$MON_PID" 2>/dev/null; then
    FOCUS_ALIVE_BEFORE_STOP=1
    kill -TERM "$MON_PID" 2>/dev/null || true
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do kill -0 "$MON_PID" 2>/dev/null || break; sleep 0.2; done
    if kill -0 "$MON_PID" 2>/dev/null; then
      kill -KILL "$MON_PID" 2>/dev/null || true
      FOCUS_ALIVE_BEFORE_STOP=0
    fi
  fi
  rm -f "$FOCUS_PID_FILE" "${BASE}.pid" "${BASE}.action.log"
fi
if [[ ! -f "$FOCUS_JSON" ]]; then
  echo "FOCUS: INVALID (missing focus summary $FOCUS_JSON)"
  FOCUS_RC=1
else
  python3 -I -c '
import json, sys
path, expected_pid, alive_before = sys.argv[1], int(sys.argv[2]), sys.argv[3] == "1"
d = json.load(open(path, "r", encoding="utf-8"))
reasons = []
if not alive_before:
    reasons.append("monitor_not_running_at_finish")
if d.get("status") != "ok":
    reasons.append("status=" + str(d.get("status")))
if not d.get("stopped_cleanly"):
    reasons.append("did_not_stop_cleanly")
if not d.get("pid_matched"):
    reasons.append("pid_not_matched")
if d.get("target_pid") != expected_pid:
    reasons.append("target_pid_mismatch:" + str(d.get("target_pid")) + "!=" + str(expected_pid))
if reasons:
    err = d.get("error")
    extra = (" error=" + str(err).splitlines()[0]) if err else ""
    print("FOCUS: INVALID (" + ", ".join(reasons) + extra + ")")
    sys.exit(1)
print(
    "FOCUS: VALID pid=" + str(d.get("target_pid"))
    + " preemptions=" + str(d.get("preemption_count", 0))
    + " total_foreground_ms=" + str(d.get("total_foreground_ms", 0))
    + " details=" + json.dumps(d.get("events", []), ensure_ascii=False)
)
' "$FOCUS_JSON" "$PID" "$FOCUS_ALIVE_BEFORE_STOP" || FOCUS_RC=1
fi
[[ $RUN_PREF_PRE == 0 ]] && rm -f "$HOME/Library/Preferences/com.spinlab.guitest.plist"
rm -rf "$LOCK"
AFTER="${BEFORE:r}_after.txt"
"$HERE/prod_fingerprint.sh" > "$AFTER" || { echo "FAIL: production fingerprint after run could not be established"; exit 1; }
if diff -q "$BEFORE" "$AFTER" >/dev/null; then echo "PASS: production content hashes unchanged ($(grep -c '^[0-9a-f]\{64\}  ' "$AFTER") content-hashed files; metadata-only: $(grep -c "^dataless  " "$AFTER") dataless)"; else echo "FAIL: production data changed:"; diff "$BEFORE" "$AFTER" | head -20; exit 1; fi
[[ $FOCUS_RC -eq 0 ]] || exit 1
