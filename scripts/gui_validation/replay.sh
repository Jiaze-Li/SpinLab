#!/bin/zsh
# Single-command pure-scripted GUI replay & objective verification runner.
# Environment-agnostic: works with host background Cua (--mode virtual-display)
# or inside a Tart guest (--mode background). Zero LLM involvement.
#
# Fail-closed: any failed step, timeout, signal interruption (SIGINT/SIGTERM),
# missing artifact/screenshot, or focus/isolation violation exits non-zero.
#
# Usage:
#   replay.sh --app <SpinLabGUITest.app> --work-dir <dir> \
#     [--mode <virtual-display|background>] \
#     [--flows <all|area_smoke,sample_gallery,three_omega_batch_screening>] \
#     [--gallery-export <dir>] [--3w-export <dir>] [--3w-result-export <dir>] \
#     [--out <report.json>] [--timeout-sec <N>] [--allow-dirty] [--skip-preflight]
#     [--host-auth <authorization-record.json>]   host runs only, with Jack's explicit authorization (see _safety.sh)
set -euo pipefail

HERE="${0:A:h}"
. "$HERE/_safety.sh"
REPO_ROOT="$(gui_val_repo_root "$HERE")"

APP=""
WORK_DIR=""
MODE="virtual-display"
FLOWS_ARG="all"
GALLERY_EXPORT=""
THREEW_EXPORT=""
THREEW_RESULT_EXPORT=""
OUT_REPORT=""
TIMEOUT_SEC=420
ALLOW_DIRTY=0
SKIP_PREFLIGHT=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) APP="${2:A}"; shift 2 ;;
    --work-dir) WORK_DIR="${2:A}"; shift 2 ;;
    --mode) MODE="$2"; shift 2 ;;
    --flows) FLOWS_ARG="$2"; shift 2 ;;
    --gallery-export) GALLERY_EXPORT="${2:A}"; shift 2 ;;
    --3w-export) THREEW_EXPORT="${2:A}"; shift 2 ;;
    --3w-result-export) THREEW_RESULT_EXPORT="${2:A}"; shift 2 ;;
    --out) OUT_REPORT="${2:A}"; shift 2 ;;
    --timeout-sec) TIMEOUT_SEC="$2"; shift 2 ;;
    --allow-dirty) ALLOW_DIRTY=1; shift ;;
    --skip-preflight) SKIP_PREFLIGHT=1; shift ;;
    --host-auth) export SPINLAB_HOST_GUI_AUTH_FILE="${2:A}"; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

[[ -n "$APP" && -n "$WORK_DIR" ]] || {
  echo "usage: $0 --app <SpinLabGUITest.app> --work-dir <dir> [--mode <virtual-display|background>] [--flows <all|...>]" >&2
  exit 2
}
gui_val_require_guest_or_host_auth "replay ($MODE)" || exit 77
case "$MODE" in
  virtual-display|background) ;;
  *) echo "refuse: unknown --mode '$MODE'" >&2; exit 2 ;;
esac

SAFE_WORK=$(gui_val_assert_safe_dir "$WORK_DIR" "$REPO_ROOT") || exit 1
mkdir -p "$SAFE_WORK/fixtures" "$SAFE_WORK/runs" "$SAFE_WORK/screenshots" "$SAFE_WORK/exports"

MANIFEST="$SAFE_WORK/manifest.json"
[[ -n "$OUT_REPORT" ]] || OUT_REPORT="$SAFE_WORK/report.json"

# SPINLAB_REPLAY_HEAD_SHA: inside a guest there is no checkout; the queue binds the commit and re-checks it on the host.
HEAD_SHA="${SPINLAB_REPLAY_HEAD_SHA:-$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || echo "")}"
BUNDLE_VER=""
if [[ -f "$APP/Contents/Info.plist" ]]; then
  BUNDLE_VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist" 2>/dev/null || true)
fi

if [[ "$FLOWS_ARG" == "all" ]]; then
  SELECTED_FLOWS=(area_smoke sample_gallery three_omega_batch_screening)
else
  SELECTED_FLOWS=("${(@s:,:)FLOWS_ARG}")
fi
[[ ${#SELECTED_FLOWS[@]} -gt 0 ]] || { echo "refuse: no flows selected" >&2; exit 2; }
for fl in "${SELECTED_FLOWS[@]}"; do
  case "$fl" in
    area_smoke|sample_gallery|three_omega_batch_screening|archive_folders_settings|archive_folders_failure|inbox_discard|publish_page|sample_history_warning|three_omega_sample_result) ;;
    *) echo "refuse: unknown flow '$fl'" >&2; exit 2 ;;
  esac
done

# Initialize manifest (fail-closed defaults: status=running, exit_code=1).
MANIFEST="$MANIFEST" HEAD_SHA="$HEAD_SHA" BUNDLE_VER="$BUNDLE_VER" MODE="$MODE" FLOWS_CSV="${(j:,:)SELECTED_FLOWS}" python3 -I - <<'PY'
import json, os
manifest = {
    "status": "running",
    "aborted": False,
    "signal": None,
    "exit_code": 1,
    "head_sha": os.environ["HEAD_SHA"],
    "bundle_version": os.environ["BUNDLE_VER"],
    "mode": os.environ["MODE"],
    "requested_flows": [x for x in os.environ["FLOWS_CSV"].split(",") if x],
    "flows": {},
}
with open(os.environ["MANIFEST"], "w", encoding="utf-8") as f:
    json.dump(manifest, f, indent=2, ensure_ascii=False)
PY

ABORT_HANDLED=0
ACTIVE_CHILD_PG_PID_FILE="$SAFE_WORK/.active_child.pid"
rm -f "$ACTIVE_CHILD_PG_PID_FILE"

handle_signal() {
  local sig_name="$1"
  local sig_code="$2"
  [[ $ABORT_HANDLED -eq 1 ]] && exit "$sig_code"
  ABORT_HANDLED=1
  trap - INT TERM
  set +e
  if [[ -f "$ACTIVE_CHILD_PG_PID_FILE" ]]; then
    local cpid
    cpid=$(cat "$ACTIVE_CHILD_PG_PID_FILE" 2>/dev/null || true)
    if [[ -n "$cpid" ]]; then
      kill -TERM -- "-$cpid" 2>/dev/null || kill -TERM "$cpid" 2>/dev/null || true
      sleep 0.3
      kill -KILL -- "-$cpid" 2>/dev/null || kill -KILL "$cpid" 2>/dev/null || true
    fi
  fi
  if [[ -n "${VD_SHARED_STATE:-}" && -f "${VD_SHARED_STATE:-}" ]]; then
    "$HERE/session_vd.sh" remove "$VD_SHARED_STATE" >/dev/null 2>&1 || true
  fi
  MANIFEST="$MANIFEST" SIG_NAME="$sig_name" SIG_CODE="$sig_code" python3 -I - <<'PY'
import json, os
m_path = os.environ["MANIFEST"]
try:
    m = json.load(open(m_path, "r", encoding="utf-8"))
except Exception:
    m = {}
m["status"] = "aborted"
m["aborted"] = True
m["signal"] = os.environ["SIG_NAME"]
m["exit_code"] = int(os.environ["SIG_CODE"])
with open(m_path, "w", encoding="utf-8") as f:
    json.dump(m, f, indent=2, ensure_ascii=False)
PY
  python3 "$HERE/verify_replay.py" --manifest "$MANIFEST" --out "$OUT_REPORT" >/dev/null 2>&1 || true
  exit "$sig_code"
}
trap 'handle_signal INT 130' INT
trap 'handle_signal TERM 143' TERM

# Step 0: Environment preflight (includes lock-screen detection #537) BEFORE launching anything.
if [[ $SKIP_PREFLIGHT -eq 0 ]]; then
  "$HERE/preflight.sh" || {
    MANIFEST="$MANIFEST" python3 -I - <<'PY'
import json, os
m = json.load(open(os.environ["MANIFEST"], "r", encoding="utf-8"))
m["status"] = "preflight_failed"
m["exit_code"] = 1
with open(os.environ["MANIFEST"], "w", encoding="utf-8") as f:
    json.dump(m, f, indent=2, ensure_ascii=False)
PY
    python3 "$HERE/verify_replay.py" --manifest "$MANIFEST" --out "$OUT_REPORT" || true
    exit 1
  }
fi

run_bounded_cmd() {
  local timeout_s="$1"
  shift
  TIMEOUT_S="$timeout_s" PID_FILE="$ACTIVE_CHILD_PG_PID_FILE" python3 -I - "$@" <<'PY'
import os, signal, subprocess, sys, time

timeout_s = float(os.environ["TIMEOUT_S"])
pid_file = os.environ["PID_FILE"]
cmd = sys.argv[1:]

proc = subprocess.Popen(cmd, start_new_session=True)
with open(pid_file, "w", encoding="utf-8") as pf:
    pf.write(str(proc.pid))

deadline = time.clock_gettime(time.CLOCK_MONOTONIC) + timeout_s
try:
    while proc.poll() is None:
        if time.clock_gettime(time.CLOCK_MONOTONIC) >= deadline:
            try:
                os.killpg(proc.pid, signal.SIGTERM)
            except OSError:
                pass
            time.sleep(0.3)
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except OSError:
                pass
            proc.wait(timeout=2)
            sys.exit(124)
        time.sleep(0.1)
    sys.exit(proc.returncode if proc.returncode is not None else 1)
finally:
    try:
        os.remove(pid_file)
    except OSError:
        pass
PY
}

prepare_flow_fixture() {
  local flow_name="$1"
  local fx_dir="$SAFE_WORK/fixtures/$flow_name"
  rm -rf "$fx_dir"
  case "$flow_name" in
    area_smoke)
      "$HERE/prepare_fixture.sh" --preset library "$fx_dir" >/dev/null
      ;;
    sample_gallery)
      local gexp="$GALLERY_EXPORT"
      if [[ -z "$gexp" ]]; then
        gexp="$SAFE_WORK/exports/gallery"
        rm -rf "$gexp"
        (cd "$REPO_ROOT" && SPINLAB_GALLERY_GUI_EXPORT_DIR="$gexp" swift test --filter SampleGalleryTests >/dev/null)
      fi
      "$HERE/prepare_fixture.sh" --preset library "$fx_dir" >/dev/null
      rm -rf "$fx_dir/library/batches"
      cp -R "$gexp/." "$fx_dir/library/"
      print -rn -- "spinlab-isolated-test-root-v1" > "$fx_dir/library/.spinlab-isolated-test-root"
      ;;
    three_omega_batch_screening)
      if [[ -n "$THREEW_EXPORT" ]]; then
        "$HERE/prepare_fixture.sh" --preset 3w-batch --export-dir "$THREEW_EXPORT" "$fx_dir" >/dev/null
      else
        "$HERE/prepare_fixture.sh" --preset 3w-batch "$fx_dir" >/dev/null
      fi
      ;;
    archive_folders_settings)
      "$HERE/prepare_fixture.sh" --preset library "$fx_dir" >/dev/null
      local af="$fx_dir/config/archive" seed="$fx_dir/cli_seed"
      mkdir -p "$af/PN_folder" "$af/PT_folder" "$af/PT_changed" "$af/SL_folder" "$seed"
      # The two starting mappings are written through the command line (#599) and kept as evidence.
      local cli=("$APP/Contents/MacOS/SpinLabGUITest" --spinlab-isolated-config "$fx_dir/config" --spinlab-isolated-library "$fx_dir/library" --inbox-agent archive-folders)
      "${cli[@]}" set --prefix PN --folder "$af/PN_folder" --library "$fx_dir/library" > "$seed/set_PN.json" 2> "$seed/set_PN.err" || true
      "${cli[@]}" set --prefix PT --folder "$af/PT_folder" --library "$fx_dir/library" > "$seed/set_PT.json" 2> "$seed/set_PT.err" || true
      "${cli[@]}" set --prefix XX --folder "$fx_dir/library" --library "$fx_dir/library" > "$seed/refused_library.json" 2> "$seed/refused_library.err" || true
      "${cli[@]}" set --prefix XX --folder "$HOME" --library "$fx_dir/library" > "$seed/refused_outside.json" 2> "$seed/refused_outside.err" || true
      "${cli[@]}" list > "$seed/list.json" 2> "$seed/list.err" || true
      ;;
    inbox_discard)
      "$HERE/prepare_fixture.sh" --preset library "$fx_dir" >/dev/null
      # Synthetic input folder in the isolated config directory, planned at start-up through the Inbox's folder-drop
      # entry (seed_inbox_drop.txt, docs/architecture/ISOLATED_LAUNCH.md): an empty PPMS run (0-byte full + slim + log)
      # holding a valid run, a stray log, and a valid run with its own log.
      local drop="$fx_dir/config/inbox_drop" empty="BATCH/PN999_run/PPMS_20260102_0304"
      mkdir -p "$drop/$empty/details" "$drop/$empty/nested" "$drop/lonely" "$drop/good"
      : > "$drop/$empty/PN999_SRO110_0deg_123w.csv"
      : > "$drop/$empty/details/PN999_SRO110_0deg_123w_full.csv"
      print -r -- "run log" > "$drop/$empty/run.log"
      print -r -- "t,v\n1,2" > "$drop/$empty/nested/PN999_SRO110_90deg_123w.csv"
      print -r -- "stray" > "$drop/lonely/stray.log"
      print -r -- "t,v\n3,4" > "$drop/good/PN999_SRO110_60deg_123w.csv"
      print -r -- "good log" > "$drop/good/good.log"
      print -r -- "inbox_drop" > "$fx_dir/config/seed_inbox_drop.txt"
      ;;
    three_omega_sample_result)
      local rexp="$THREEW_RESULT_EXPORT"
      if [[ -z "$rexp" ]]; then
        rexp="$SAFE_WORK/exports/3w_result"
        rm -rf "$rexp"
        (cd "$REPO_ROOT" && SPINLAB_3W_RESULT_GUI_EXPORT_DIR="$rexp" swift test --filter resultWithoutChoosingRT >/dev/null)
      fi
      "$HERE/prepare_fixture.sh" --preset library "$fx_dir" >/dev/null
      rm -rf "$fx_dir/library/batches"
      cp -R "$rexp/." "$fx_dir/library/"
      print -rn -- "spinlab-isolated-test-root-v1" > "$fx_dir/library/.spinlab-isolated-test-root"
      ;;
    sample_history_warning)
      "$HERE/prepare_fixture.sh" --preset library "$fx_dir" >/dev/null
      print -r -- "not a history" > "$fx_dir/library/batches/PN/PN99/samples/PN99|b|STO|111/sample_change_log.json"
      python3 -I - "$fx_dir/library/batches/PN/PN99/samples/PN99|b|STO|111/sample.json" <<'PY'
import json, sys
sample = json.load(open(sys.argv[1], encoding="utf-8"))
sample.update(numericTags={"thickness": 12}, numericDisplay={"thickness": "12 nm"})  # a value that a Sample edit may change
json.dump(sample, open(sys.argv[1], "w", encoding="utf-8"), indent=2)
PY
      ;;
    publish_page)
      "$HERE/prepare_fixture.sh" --preset library "$fx_dir" >/dev/null
      python3 -I - "$fx_dir" <<'PY'
import json, os, shutil, socket, subprocess, sys
fx = sys.argv[1]
cfg = os.path.join(fx, "config")
lib = os.path.join(fx, "library")
remote = os.path.join(cfg, "remote.git")
web = os.path.join(cfg, "web")
rp = os.path.join(cfg, "research-publish")
os.makedirs(rp, exist_ok=True)
with socket.socket() as s:
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
with open(os.path.join(cfg, "site_port"), "w") as f: f.write(str(port))  # publish_site.py listens there during the flow
subprocess.check_call(["git", "init", "--bare", "-b", "main", remote], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
subprocess.check_call(["git", "clone", "-q", remote, web], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
with open(os.path.join(web, "index.html"), "w") as f: f.write("hello")
subprocess.check_call(["git", "-C", web, "config", "user.name", "gui-test"])
subprocess.check_call(["git", "-C", web, "config", "user.email", "gui-test@example.com"])
subprocess.check_call(["git", "-C", web, "add", "-A"])
subprocess.check_call(["git", "-C", web, "commit", "-q", "-m", "Seed"])
subprocess.check_call(["git", "-C", web, "push", "-q", "-u", "origin", "main"])
settings_path = os.path.join(cfg, "library_settings.json")
settings = json.load(open(settings_path)) if os.path.exists(settings_path) else {}
settings["rootPath"] = lib
settings["webLibraryRepoPath"] = web
settings.setdefault("allowedBatchPrefixes", ["PN"])  # required: without it the app ignores the whole file
with open(settings_path, "w") as f: json.dump(settings, f, indent=2)
# Research topics live in a V2 Library: turn the synthetic library preset into an empty one.
shutil.rmtree(os.path.join(lib, "batches"))
for folder in ("records/samples", "records/batches", "index"): os.makedirs(os.path.join(lib, folder), exist_ok=True)
with open(os.path.join(lib, "_spinlab", "layout_version.json"), "w") as f: json.dump({"version": 2}, f)
lib_id = "lib-gui-publish-test"
with open(os.path.join(lib, "_spinlab", "library_identity.json"), "w") as f:
    json.dump({"schemaVersion": 1, "libraryId": lib_id, "createdAt": "2026-12-20T00:00:00Z"}, f)
for tid, title, upd, summary, local_only in [
    ("top_gui_held", "Held draft study", "upd_held_1", "Local draft update", True),
    ("top_gui_failed", "Retried study", "upd_fail_1", "Failed sync update", False),
]:
    tdir = os.path.join(lib, "records", "research", tid)
    udir = os.path.join(tdir, "updates", upd)
    os.makedirs(udir, exist_ok=True)
    with open(os.path.join(tdir, "topic.json"), "w") as f:
        json.dump({
            "schema": "spinlab.research-topic/v1", "id": tid, "title": title,
            "question": "Synthetic GUI test question", "createdAt": "2026-12-20T00:00:00Z",
            "updateIDs": [upd],
        }, f, indent=2)
    with open(os.path.join(udir, "update.json"), "w") as f:
        json.dump({
            "schema": "spinlab.research-update/v1", "id": upd, "topicID": tid,
            "createdAt": "2026-12-20T00:00:00Z", "contentDigest": "synthetic", "kind": "newMeasurement",
            "title": title + " update", "summary": summary, "author": {"kind": "agent", "name": "gui-test"}, "appVersion": "test",
            "claims": [{"id": "c1", "text": "Synthetic claim", "state": "uncertain", "change": "new", "against": [],
                        "limits": ["MARKER_LIMIT"], "counterEvidence": [], "evidence": ["e1"]}],
            "synthesis": {"known": [], "uncertain": [{"updateID": upd, "claimID": "c1"}], "conflicts": [], "next": ["MARKER_NEXT"]},
            "evidence": [{"id": "e1", "sampleUID": "smp_gui", "quantity": "MARKER_EVIDENCE", "value": 0.125, "unit": "Ohm",
                          "datasets": [], "parameters": {}, "figures": []}],
            "samples": [], "inputs": {"selected": 0, "analyzed": 0, "excluded": 0, "failed": 0, "items": []},
            "figures": [], "coverage": [],
            "localOnly": local_only,
        }, f, indent=2)
with open(os.path.join(rp, "pending-scope-request.json"), "w") as f:
    json.dump({
        "schema": "spinlab.research-publish-scope-request/v1",
        "libraryID": lib_id, "remote": remote, "branch": "main",
        "site": f"http://127.0.0.1:{port}/", "audience": "Synthetic GUI test group",
        "allTopics": True, "topicIDs": [], "requestedAt": "2026-12-20T07:00:00Z",
    }, f, indent=2)
with open(os.path.join(rp, "sync-state.json"), "w") as f:
    json.dump({
        "schema": "spinlab.research-sync-state/v1",
        "topics": {
            "top_gui_held": {
                "topicID": "top_gui_held", "libraryID": lib_id, "latestUpdateID": "upd_held_1",
                "syncState": "savedHere", "holdReason": "localOnly",
                "pageReadableVerified": False, "heldLocalUpdateIDs": ["upd_held_1"],
                "eligibleUpdateIDs": [], "lastError": "Marked local only when saved.",
            },
            "top_gui_failed": {
                "topicID": "top_gui_failed", "libraryID": lib_id, "latestUpdateID": "upd_fail_1",
                "syncState": "syncPending", "pageReadableVerified": False,
                "pendingUpdateID": "upd_fail_1", "heldLocalUpdateIDs": [],
                "eligibleUpdateIDs": ["upd_fail_1"], "lastError": "Remote was unreachable on the last try.",
                "lastAttemptAt": "2026-12-20T07:05:00Z",
            },
        },
    }, f, indent=2)
PY
      ;;
    archive_folders_failure)
      "$HERE/prepare_fixture.sh" --preset library "$fx_dir" >/dev/null
      local af="$fx_dir/config/archive" seed="$fx_dir/cli_seed"
      mkdir -p "$af/PN_folder" "$af/PT_folder" "$af/PT_changed" "$af/SL_folder" "$seed"
      local cli=("$APP/Contents/MacOS/SpinLabGUITest" --spinlab-isolated-config "$fx_dir/config" --spinlab-isolated-library "$fx_dir/library" --inbox-agent archive-folders)
      "${cli[@]}" set --prefix PN --folder "$af/PN_folder" --library "$fx_dir/library" > "$seed/set_PN.json" 2> "$seed/set_PN.err" || true
      "${cli[@]}" set --prefix PT --folder "$af/PT_folder" --library "$fx_dir/library" > "$seed/set_PT.json" 2> "$seed/set_PT.err" || true
      "${cli[@]}" list > "$seed/list.json" 2> "$seed/list.err" || true
      # Synthetic settings folder only: read-only, so the final settings write fails (restored by the between script).
      chmod 0500 "$fx_dir/config"
      ;;
  esac
  print -r -- "$fx_dir"
}

run_one_flow() {
  local flow_name="$1"
  local vd_state_arg="${2:-}"
  local fx_dir
  fx_dir=$(prepare_flow_fixture "$flow_name")
  local run_dir="$SAFE_WORK/runs/$flow_name"
  local shots_root="$SAFE_WORK/screenshots/$flow_name"
  rm -rf "$run_dir" "$shots_root"
  mkdir -p "$run_dir" "$shots_root"
  [[ -d "$fx_dir/cli_seed" ]] && cp -R "$fx_dir/cli_seed" "$run_dir/cli_seed"

  local sess_args=(
    "${SPINLAB_GUI_RUN_SESSION_SH:-$HERE/run_session.sh}"
    --app "$APP"
    --fixture "$fx_dir"
    --run-dir "$run_dir"
    --mode "$MODE"
    --label "$flow_name"
  )
  [[ -n "$vd_state_arg" ]] && sess_args+=(--vd-state "$vd_state_arg")
  [[ $SKIP_PREFLIGHT -eq 1 ]] && sess_args+=(--skip-preflight)

  local shots_json="{}"
  case "$flow_name" in
    area_smoke)
      mkdir -p "$shots_root/launch1"
      sess_args+=(--preset library --flow "$HERE/area_smoke_flow.js" --shots "$shots_root/launch1")
      shots_json="{\"launch1\":\"$shots_root/launch1\"}"
      ;;
    sample_gallery)
      mkdir -p "$shots_root/launch1" "$shots_root/launch2"
      sess_args+=(
        --preset library
        --flow "$HERE/sample_gallery_flow.js"
        --flow2 "$HERE/sample_gallery_flow.js"
        --shots "$shots_root/launch1"
        --shots2 "$shots_root/launch2"
      )
      shots_json="{\"launch1\":\"$shots_root/launch1\",\"launch2\":\"$shots_root/launch2\"}"
      ;;
    three_omega_batch_screening)
      mkdir -p "$shots_root/launch1" "$shots_root/launch2"
      sess_args+=(
        --preset 3w-batch
        --require-mappings
        --flow "$HERE/three_omega_batch_screening_flow.js"
        --flow2 "$HERE/three_omega_batch_screening_flow.js"
        --shots "$shots_root/launch1"
        --shots2 "$shots_root/launch2"
      )
      shots_json="{\"launch1\":\"$shots_root/launch1\",\"launch2\":\"$shots_root/launch2\"}"
      ;;
  esac

  if [[ "$flow_name" == inbox_discard ]]; then
    mkdir -p "$shots_root/launch1"
    sess_args+=(--preset library --flow "$HERE/inbox_discard_flow.js" --shots "$shots_root/launch1")
    shots_json="{\"launch1\":\"$shots_root/launch1\"}"
  fi

  if [[ "$flow_name" == archive_folders_settings ]]; then
    shots_json="{\"launch1\":\"$shots_root/launch1\",\"launch2\":\"$shots_root/launch2\"}"
    mkdir -p "$shots_root/launch1" "$shots_root/launch2"
    sess_args+=(
      --preset library
      --flow "$HERE/archive_folders_settings_flow.js"
      --flow2 "$HERE/archive_folders_settings_flow.js"
      --shots "$shots_root/launch1"
      --shots2 "$shots_root/launch2"
    )
    # objective record of the settings file while each launch runs (file_watch.py, started by run_flow.sh)
    sess_args=(env "SPINLAB_GUI_WATCH_FILE=$fx_dir/config/library_settings.json" "SPINLAB_GUI_BETWEEN_SCRIPT=$HERE/archive_folders_between.sh" "${sess_args[@]}")
  fi

  if [[ "$flow_name" == sample_history_warning ]]; then
    shots_json="{\"launch1\":\"$shots_root/launch1\"}"
    mkdir -p "$shots_root/launch1"
    sess_args+=(--preset library --flow "$HERE/sample_history_warning_flow.js" --shots "$shots_root/launch1")
  fi

  if [[ "$flow_name" == three_omega_sample_result ]]; then
    shots_json="{\"launch1\":\"$shots_root/launch1\"}"
    mkdir -p "$shots_root/launch1"
    sess_args+=(--preset library --flow "$HERE/three_omega_sample_result_flow.js" --shots "$shots_root/launch1")
  fi

  if [[ "$flow_name" == publish_page ]]; then
    # its Library holds research topics and, on purpose, no Sample: the other presets require one
    shots_json="{\"launch1\":\"$shots_root/launch1\"}"
    mkdir -p "$shots_root/launch1"
    sess_args+=(
      --preset empty
      --flow "$HERE/publish_page_flow.js"
      --shots "$shots_root/launch1"
    )
  fi

  if [[ "$flow_name" == archive_folders_failure ]]; then
    shots_json="{\"launch1\":\"$shots_root/launch1\",\"launch2\":\"$shots_root/launch2\"}"
    mkdir -p "$shots_root/launch1" "$shots_root/launch2"
    sess_args+=(
      --preset library
      --flow "$HERE/archive_folders_failure_flow.js"
      --flow2 "$HERE/archive_folders_failure_flow.js"
      --shots "$shots_root/launch1"
      --shots2 "$shots_root/launch2"
    )
    sess_args=(env "SPINLAB_GUI_WATCH_FILE=$fx_dir/config/library_settings.json" "SPINLAB_GUI_BETWEEN_SCRIPT=$HERE/archive_folders_failure_between.sh" "${sess_args[@]}")
  fi

  local rc=0 site_pid=""
  if [[ "$flow_name" == publish_page ]]; then
    python3 "$HERE/publish_site.py" "$fx_dir/config/remote.git" "$(<"$fx_dir/config/site_port")" >/dev/null 2>&1 &
    site_pid=$!
  fi
  run_bounded_cmd "$TIMEOUT_SEC" "${sess_args[@]}" || rc=$?
  if [[ -n "$site_pid" ]]; then kill "$site_pid" 2>/dev/null || true; fi
  if [[ "$flow_name" == inbox_discard ]]; then
    # state after the confirm step: guest Trash, what is left of the synthetic drop, anything stored for the empty run
    python3 -I - "$fx_dir" "$run_dir/post_confirm.json" <<'PY'
import json, os, sys
fx, out = sys.argv[1:3]
drop = os.path.join(fx, "config", "inbox_drop")
def walk(root):
    return sorted(os.path.relpath(os.path.join(d, f), root) for d, _, fs in os.walk(root) for f in fs)
trash_dir = os.path.expanduser("~/.Trash")
try:
    trash = sorted(os.listdir(trash_dir))
    trash_error = None
except OSError as exc:
    trash, trash_error = None, str(exc)
stored = sorted(os.path.relpath(os.path.join(d, f), fx) for d, _, fs in os.walk(fx) for f in fs if f.startswith("PN999_SRO110_0deg_123w"))
json.dump({"drop_left": walk(drop), "trash": trash, "trash_error": trash_error, "stored_for_empty_run": stored,
           "valid_csv_bytes": {k: os.path.getsize(os.path.join(drop, k)) for k in ("good/PN999_SRO110_60deg_123w.csv",)
                               if os.path.isfile(os.path.join(drop, k))}}, open(out, "w"), indent=2)
PY
  fi
  if [[ "$flow_name" == publish_page ]]; then
    # what the app recorded about each topic, what is left of the authorization, and which files reached the synthetic remote
    python3 -I - "$fx_dir/config" "$run_dir/publish_state.json" <<'PY'
import json, os, subprocess, sys
cfg, out = sys.argv[1:3]
rp = os.path.join(cfg, "research-publish")
files = subprocess.run(["git", "-C", os.path.join(cfg, "remote.git"), "ls-tree", "-r", "--name-only", "main"],
                       capture_output=True, text=True).stdout.split("\n")
json.dump({"topics": json.load(open(os.path.join(rp, "sync-state.json"), encoding="utf-8")).get("topics"),
           "authorization_left": [n for n in ("scope.json", "pending-scope-request.json") if os.path.exists(os.path.join(rp, n))],
           "remote_files": [f for f in files if f]}, open(out, "w"), indent=2)
PY
  fi
  if [[ "$flow_name" == three_omega_sample_result ]]; then
    # what the app stored: every saved result in the Library, by the name of its Result Definition
    python3 -I - "$fx_dir/library" "$run_dir/stored_results.json" <<'PY'
import json, os, sys
root, out = sys.argv[1:3]
names, stored = {}, []
for d, _, fs in os.walk(root):
    for f in (x for x in fs if x.endswith(".json")):
        try:
            data = json.load(open(os.path.join(d, f), encoding="utf-8"))
        except ValueError:
            continue
        if not isinstance(data, dict):
            continue
        for item in data.get("definitions") or []:
            if isinstance(item, dict) and "definitionID" in item:
                names[item["definitionID"]] = item.get("name")
        if f == "sample.json" and isinstance(data.get("results"), dict):
            stored += list(data["results"].items())
json.dump([{"name": names.get(k), **v} for k, v in stored], open(out, "w", encoding="utf-8"), indent=2, ensure_ascii=False)
PY
  fi
  # a failed run can leave the synthetic settings folder read-only: make it removable again
  [[ "$flow_name" == archive_folders_failure && -d "$fx_dir/config" ]] && chmod u+rwx "$fx_dir/config"
  local timed_out=0
  [[ $rc -eq 124 ]] && timed_out=1

  MANIFEST="$MANIFEST" FLOW_NAME="$flow_name" RUN_DIR="$run_dir" SHOTS_JSON="$shots_json" FLOW_RC="$rc" TIMED_OUT="$timed_out" python3 -I - <<'PY'
import json, os
m_path = os.environ["MANIFEST"]
m = json.load(open(m_path, "r", encoding="utf-8"))
m["flows"][os.environ["FLOW_NAME"]] = {
    "run_dir": os.environ["RUN_DIR"],
    "shots_dirs": json.loads(os.environ["SHOTS_JSON"]),
    "exit_code": int(os.environ["FLOW_RC"]),
    "timed_out": os.environ["TIMED_OUT"] == "1",
    "aborted": False,
}
with open(m_path, "w", encoding="utf-8") as f:
    json.dump(m, f, indent=2, ensure_ascii=False)
PY
  return $rc
}

SUITE_RC=0
VD_SHARED_STATE=""
if [[ "$MODE" == "virtual-display" ]]; then
  VD_SHARED_STATE="$SAFE_WORK/task_vd.json"
  rm -f "$VD_SHARED_STATE"
  "$HERE/session_vd.sh" create "$VD_SHARED_STATE" --session "spinlab-replay-$$" || exit 1
fi

cleanup_suite_vd() {
  if [[ -n "$VD_SHARED_STATE" && -f "$VD_SHARED_STATE" ]]; then
    "$HERE/session_vd.sh" remove "$VD_SHARED_STATE" || true
  fi
}

for fl in "${SELECTED_FLOWS[@]}"; do
  run_one_flow "$fl" "$VD_SHARED_STATE" || {
    SUITE_RC=$?
    break
  }
done

cleanup_suite_vd

MANIFEST="$MANIFEST" SUITE_RC="$SUITE_RC" python3 -I - <<'PY'
import json, os
m_path = os.environ["MANIFEST"]
rc = int(os.environ["SUITE_RC"])
m = json.load(open(m_path, "r", encoding="utf-8"))
m["status"] = "ok" if rc == 0 else "failed"
m["exit_code"] = rc
with open(m_path, "w", encoding="utf-8") as f:
    json.dump(m, f, indent=2, ensure_ascii=False)
PY

VERIFY_ARGS=(--manifest "$MANIFEST" --out "$OUT_REPORT")
[[ $ALLOW_DIRTY -eq 1 ]] && VERIFY_ARGS+=(--allow-dirty)

VERIFY_RC=0
python3 "$HERE/verify_replay.py" "${VERIFY_ARGS[@]}" || VERIFY_RC=$?

if [[ $SUITE_RC -ne 0 ]]; then
  exit "$SUITE_RC"
fi
exit "$VERIFY_RC"
