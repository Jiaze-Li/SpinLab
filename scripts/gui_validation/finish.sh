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
if [[ -f "$FOCUS_PID_FILE" ]]; then
  MON_PID=$(cat "$FOCUS_PID_FILE" 2>/dev/null || true)
  if [[ -n "$MON_PID" ]] && kill -0 "$MON_PID" 2>/dev/null; then
    kill -TERM "$MON_PID" 2>/dev/null || true
    for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$MON_PID" 2>/dev/null || break; sleep 0.2; done
  fi
  rm -f "$FOCUS_PID_FILE" "${BASE}.pid" "${BASE}.action.log"
fi
if [[ -f "$FOCUS_JSON" ]]; then
  python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print("FOCUS: preemptions=" + str(d.get("preemption_count",0)) + " total_foreground_ms=" + str(d.get("total_foreground_ms",0)) + " details=" + json.dumps(d.get("events",[]), ensure_ascii=False))' "$FOCUS_JSON" || true
fi
[[ $RUN_PREF_PRE == 0 ]] && rm -f "$HOME/Library/Preferences/com.spinlab.guitest.plist"
rm -rf "$LOCK"
AFTER="${BEFORE:r}_after.txt"
"$HERE/prod_fingerprint.sh" > "$AFTER" || { echo "FAIL: production fingerprint after run could not be established"; exit 1; }
if diff -q "$BEFORE" "$AFTER" >/dev/null; then echo "PASS: production content hashes unchanged ($(grep -c '^[0-9a-f]\{64\}  ' "$AFTER") content-hashed files; metadata-only: $(grep -c "^dataless  " "$AFTER") dataless)"; else echo "FAIL: production data changed:"; diff "$BEFORE" "$AFTER" | head -20; exit 1; fi
