#!/bin/zsh
# Pilot only (PR 536), not part of the formal acceptance flow.
# Runs INSIDE a disposable Tart guest. Unpacks the host-built kit, assembles synthetic fixtures and
# replays the existing scripted flows with run_session.sh in background mode (the guest display is
# already isolated from the host, so no virtual display is created).
# Usage: guest_run.sh <shared-kit-dir> <shared-out-dir> <step...>   steps: offline smoke gallery 3w extra
set -uo pipefail
export PATH="$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"
SHARE="$1"; OUT="$2"; shift 2
P="$HOME/pilot"; rm -rf "$P"; mkdir -p "$P"
tar xzf "$SHARE/kit.tgz" -C "$P"
K="$P/kit"; G="$K/repo/scripts/gui_validation"; APP="$K/app/SpinLabGUITest.app"; W="$P/work"
mkdir -p "$OUT"
log() { print -r -- "$(date +%s) $*" | tee -a "$OUT/guest_steps.log"; }
cua-driver status >/dev/null 2>&1 || { (nohup cua-driver serve >"$OUT/cua-serve.log" 2>&1 &); sleep 4; }
cua-driver permissions status --json > "$OUT/cua_permissions.json" 2>&1
"$K/guest_assemble.sh" "$K" "$W" > "$OUT/assemble.log" 2>&1 || { log "assemble FAIL"; exit 1; }
log "bundle CFBundleVersion=$(defaults read "$APP/Contents/Info.plist" CFBundleVersion)"
step() {  # step <name> <cmd...>
  local name="$1"; shift
  local t0=$(date +%s)
  "$@" > "$OUT/$name.log" 2>&1; local rc=$?
  log "STEP $name rc=$rc secs=$(( $(date +%s) - t0 ))"
  return 0
}
"$G/prepare_fixture.sh" --preset library "$W/fx_menu" >/dev/null
for s in "$@"; do
  case "$s" in
    offline) step offline python3 "$G/test_harness_offline.py"
      step offline_brewpy env PATH="/opt/homebrew/bin:$PATH" python3 "$G/test_harness_offline.py" ;;
    probe) step probe /bin/zsh -c 'sysctl -n kern.boottime; date +%s; python3 -c "import time,sys;print(sys.version.split()[0], time.monotonic())"; /opt/homebrew/bin/python3 -c "import time;print(time.monotonic())"' ;;
    smoke)
      "$G/prepare_fixture.sh" --preset library "$W/fx_smoke" >/dev/null
      step smoke_selftest "$G/selftest.sh" "$APP" "$W/fx_smoke"
      step smoke "$G/run_session.sh" --mode background --app "$APP" --fixture "$W/fx_smoke" --run-dir "$W/run_smoke" \
        --flow "$G/area_smoke_flow.js" --label smoke ;;
    gallery)
      mkdir -p "$W/run_gallery/shots1" "$W/run_gallery/shots2"
      step gallery "$G/run_session.sh" --mode background --app "$APP" --fixture "$W/fx_gallery" --run-dir "$W/run_gallery" \
        --flow "$G/sample_gallery_flow.js" --flow2 "$G/sample_gallery_flow.js" \
        --shots "$W/run_gallery/shots1" --shots2 "$W/run_gallery/shots2" --label gallery ;;
    3w)
      mkdir -p "$W/run_3w/shots1" "$W/run_3w/shots2"
      step 3w "$G/run_session.sh" --mode background --require-mappings --app "$APP" --fixture "$W/fx_3w" --run-dir "$W/run_3w" \
        --flow "$G/three_omega_batch_screening_flow.js" --flow2 "$G/three_omega_batch_screening_flow.js" \
        --shots "$W/run_3w/shots1" --shots2 "$W/run_3w/shots2" --label 3w-batch ;;
    extra)
      mkdir -p "$W/run_extra/shots1"; touch "$W/extra.marker"
      step extra "$G/run_session.sh" --mode background --app "$APP" --fixture "$W/fx_extra" --run-dir "$W/run_extra" \
        --flow "$SHARE/pdf_export_flow.js" --shots "$W/run_extra/shots1" --label extra
      step extra_pdfcheck /bin/zsh -c 'f=$(find "$HOME" -name "*.pdf" -newer "$1" -not -path "*/Library/*" 2>/dev/null | head -1); [[ -n "$f" ]] || { echo "no new PDF"; exit 1; }; ls -la "$f"; file "$f"; head -c 5 "$f"; echo; mdls -name kMDItemNumberOfPages "$f" 2>/dev/null; cp "$f" "$2/"' _ "$W/extra.marker" "$W/run_extra"
      step menu /bin/zsh -c '
        set -e; G="$1"; APP="$2"; FX="$3"; RD="$4"; mkdir -p "$RD"
        "$G/preflight.sh" "$APP" "$FX"
        "$G/prod_fingerprint.sh" > "$RD/prod_before.txt"
        "$G/launch.sh" "$APP" "$FX" "$RD/run.json"
        PID=$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))[\"pid\"])" "$RD/run.json")
        sleep 3
        cua-driver call list_windows "{\"pid\":$PID}" | python3 -c "import json,sys;print(\"before:\",[w.get(\"title\") for w in json.load(sys.stdin)[\"windows\"]])"
        rc=0; cua-driver call invoke_menu "{\"pid\":$PID,\"path\":[\"SpinLabGUITest\",\"About SpinLabGUITest\"]}" || rc=$?
        echo "invoke_menu rc=$rc"; sleep 2
        cua-driver call list_windows "{\"pid\":$PID}" | python3 -c "import json,sys;t=[w.get(\"title\") for w in json.load(sys.stdin)[\"windows\"]];print(\"after:\",t)"
        "$G/finish.sh" "$RD/run.json" "$RD/prod_before.txt"
        exit $rc' _ "$G" "$APP" "$W/fx_menu" "$W/run_menu" ;;
  esac
done
# Evidence back to the host (synthetic data only).
for d in "$W"/run_*(N); do cp -R "$d" "$OUT/"; done
log "DONE"
