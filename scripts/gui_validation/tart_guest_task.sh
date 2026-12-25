#!/bin/zsh
# Runs INSIDE the disposable Tart guest, one task per call. Unpacks the host-built kit and replays the
# committed flows with replay.sh in background mode (the guest display is isolated from the host, so no
# virtual display is created). Writes only into <out-dir>, the per-batch share.
# Usage: tart_guest_task.sh <kit.tgz> <out-dir> <flows> <sha>
set -uo pipefail
export PATH="$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"
[[ $# -eq 4 ]] || { echo "usage: $0 <kit.tgz> <out-dir> <flows> <sha>" >&2; exit 2; }
KIT="$1"; OUT="$2"; FLOWS="$3"; SHA="$4"
P="$HOME/spinlab-queue-task"; rm -rf "$P"; mkdir -p "$P" "$OUT"
tar xzf "$KIT" -C "$P" || exit 1
K="$P/kit"; G="$K/repo/scripts/gui_validation"; APP="$K/app/SpinLabGUITest.app"; W="$P/work"
# The daemon outlives the task and writes again when the guest shuts down, so its log stays in the guest: only the copy made
# at the end goes to the evidence, which is hashed right after this script returns.
SERVE_LOG="$HOME/spinlab-cua-serve.log"
cua-driver status >/dev/null 2>&1 || { (nohup cua-driver serve >"$SERVE_LOG" 2>&1 &); sleep 4; }
cua-driver permissions status --json > "$OUT/cua_permissions.json" 2>&1
ARGS=(--app "$APP" --work-dir "$W" --mode background --flows "$FLOWS" --out "$W/report.json")
[[ -d "$K/exp_gallery" ]] && ARGS+=(--gallery-export "$K/exp_gallery")
[[ -d "$K/exp_3w" ]] && ARGS+=(--3w-export "$K/exp_3w")
[[ -d "$K/exp_3w_result" ]] && ARGS+=(--3w-result-export "$K/exp_3w_result")
export SPINLAB_REPLAY_HEAD_SHA="$SHA"
T0=$(date +%s)
caffeinate -dimsu "$G/replay.sh" "${ARGS[@]}" > "$OUT/replay.log" 2>&1; RC=$?
mkdir -p "$OUT/work"
for f in manifest.json report.json runs screenshots; do [[ -e "$W/$f" ]] && cp -R "$W/$f" "$OUT/work/"; done
[[ -f "$SERVE_LOG" ]] && cp "$SERVE_LOG" "$OUT/cua-serve.log"
HV=$(sysctl -n kern.hv_vmm_present 2>/dev/null || echo 0)
SW=$(sw_vers -productVersion)
CUA=$(cua-driver --version 2>&1 | head -1)
SECS=$(( $(date +%s) - T0 ))
python3 -I - "$OUT/guest_meta.json" "$W" "$RC" "$HV" "$SW" "$CUA" "$SECS" <<'PY'
import json, sys
out, work, rc, hv, sw, cua, secs = sys.argv[1:8]
json.dump({"guest_prefix": work, "replay_exit_code": int(rc), "hv_vmm_present": int(hv),
           "macos": sw, "cua_version": cua, "replay_seconds": int(secs)}, open(out, "w"), indent=2)
PY
exit $RC
