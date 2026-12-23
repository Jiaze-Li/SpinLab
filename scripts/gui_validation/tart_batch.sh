#!/bin/zsh
# Executor of the local acceptance queue: ONE disposable Tart clone per batch, one task after another,
# then shut down, delete the clone, unmount the image if this batch mounted it. The host only compiles.
# Started by `gui_queue.py run`; do not call it for GUI work any other way. It never creates a virtual display
# and never touches the host desktop: all GUI input happens inside the guest.
#
#   tart_batch.sh run <batch-id> <task-id>...
#   tart_batch.sh cleanup <batch-id>        (after a crash: stop/delete the clone, unmount, remove scratch)
#   tart_batch.sh preflight                 (verify Tart binary + storage + master VM; exit 76 if unavailable)
#
# Configuration comes from the runner's environment (SPINLAB_TART_BIN, SPINLAB_TART_HOME, SPINLAB_TART_IMAGE,
# SPINLAB_TART_MASTER_VM), written by the user into the queue's untracked config.json. See README.md.
set -uo pipefail

HERE="${0:A:h}"
REPO_ROOT="$(cd "$HERE/../.." && pwd -P)"
CMD="${1:-}"
if [[ "$CMD" == preflight ]]; then
  shift 1 2>/dev/null || true
  BATCH="preflight"
else
  BATCH="${2:-}"
  shift 2 2>/dev/null || true
  [[ "$CMD" == run || "$CMD" == cleanup ]] && [[ -n "$BATCH" ]] || { echo "usage: $0 <run|cleanup|preflight> [batch-id] [task-id...]" >&2; exit 2; }
fi

Q="${SPINLAB_GUI_QUEUE_DIR:?SPINLAB_GUI_QUEUE_DIR not set}"
PY="${SPINLAB_GUI_QUEUE_PY:-$HERE/gui_queue.py}"
TART="${SPINLAB_TART_BIN:-tart}"
export TART_HOME="${SPINLAB_TART_HOME:?SPINLAB_TART_HOME not set}"
IMAGE="${SPINLAB_TART_IMAGE:-}"
MASTER="${SPINLAB_TART_MASTER_VM:-spinlab-master}"
VM="spinlab-run-$BATCH"
BD="$Q/batches/$BATCH"
OUT="$BD/out"; SHARE="$BD/share"; METRICS="$BD/metrics"
VM_PID_FILE="$BD/tart.pid"; SAMPLER_PID_FILE="$BD/sampler.pid"; ATTACHED_FILE="$BD/attached.dev"

stop_and_delete_vm() {
  if [[ -f "$VM_PID_FILE" ]]; then
    "$TART" stop "$VM" >/dev/null 2>&1 || true
    local p; p=$(cat "$VM_PID_FILE" 2>/dev/null)
    [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null && kill -TERM "$p" 2>/dev/null
    sleep 1
    [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null && kill -KILL "$p" 2>/dev/null
    rm -f "$VM_PID_FILE"
  fi
  "$TART" stop "$VM" >/dev/null 2>&1 || true
  "$TART" delete "$VM" >/dev/null 2>&1 || true
}

stop_sampler() {
  [[ -f "$SAMPLER_PID_FILE" ]] || return 0
  local p; p=$(cat "$SAMPLER_PID_FILE" 2>/dev/null)
  [[ -n "$p" ]] && kill "$p" 2>/dev/null
  rm -f "$SAMPLER_PID_FILE"
}

detach_if_attached() {
  [[ -f "$ATTACHED_FILE" ]] || return 0
  hdiutil detach "$(cat "$ATTACHED_FILE")" >/dev/null 2>&1 || hdiutil detach -force "$(cat "$ATTACHED_FILE")" >/dev/null 2>&1 || true
  rm -f "$ATTACHED_FILE"
}

cleanup_batch() {
  stop_sampler
  # the clone lives on the image: make sure the image is reachable before deleting it
  if [[ -d "$TART_HOME/vms" ]]; then stop_and_delete_vm; fi
  detach_if_attached
  rm -rf "$BD/kits" "$SHARE" "$OUT"
  for w in "$Q"/worktrees/*(N); do git -C "$REPO_ROOT" worktree remove --force "$w" >/dev/null 2>&1 || rm -rf "$w"; done
  git -C "$REPO_ROOT" worktree prune >/dev/null 2>&1 || true
}

if [[ "$CMD" == preflight ]]; then
  "$TART" --version >/dev/null 2>&1 || { echo "tart binary not available: $TART" >&2; exit 76; }
  preflight_dev=""
  if [[ ! -d "$TART_HOME/vms" ]]; then
    [[ -n "$IMAGE" && -e "$IMAGE" ]] || { echo "storage offline: Tart image not reachable" >&2; exit 76; }
    preflight_dev=$(hdiutil attach "$IMAGE" 2>/dev/null | awk 'NR==1 {print $1}')
    for i in {1..30}; do [[ -d "$TART_HOME/vms" ]] && break; sleep 1; done
    if [[ ! -d "$TART_HOME/vms" ]]; then
      [[ -n "$preflight_dev" ]] && { hdiutil detach "$preflight_dev" >/dev/null 2>&1 || hdiutil detach -force "$preflight_dev" >/dev/null 2>&1 || true; }
      echo "Tart storage did not come up" >&2; exit 76
    fi
  fi
  rc=0
  "$TART" get "$MASTER" >/dev/null 2>&1 || { echo "master VM '$MASTER' not found" >&2; rc=76; }
  if [[ -n "$preflight_dev" ]]; then
    hdiutil detach "$preflight_dev" >/dev/null 2>&1 || hdiutil detach -force "$preflight_dev" >/dev/null 2>&1 || true
  fi
  exit $rc
fi

if [[ "$CMD" == cleanup ]]; then
  # after a crash the mount may have been made by the dead runner: attach again only to delete the clone
  if [[ ! -d "$TART_HOME/vms" && -n "$IMAGE" && -e "$IMAGE" ]]; then
    dev=$(hdiutil attach "$IMAGE" 2>/dev/null | awk 'NR==1 {print $1}')
    [[ -n "$dev" ]] && { mkdir -p "$BD"; print -r -- "$dev" > "$ATTACHED_FILE"; }
  fi
  cleanup_batch
  echo "cleanup done for $BATCH"
  exit 0
fi

mkdir -p "$BD" "$OUT" "$SHARE" "$METRICS" "$BD/kits"
ABORTED=0
on_signal() { ABORTED=1; echo "signal received: finishing cleanup" >&2; }
trap on_signal INT TERM
trap 'cleanup_batch' EXIT

# ---- storage: mount the image if it is not mounted (and remember that we did, to unmount it again)
if [[ ! -d "$TART_HOME/vms" ]]; then
  [[ -n "$IMAGE" && -e "$IMAGE" ]] || { echo "storage offline: Tart image not reachable" >&2; exit 76; }
  dev=$(hdiutil attach "$IMAGE" 2>/dev/null | awk 'NR==1 {print $1}')
  [[ -n "$dev" ]] && print -r -- "$dev" > "$ATTACHED_FILE"
  for i in {1..30}; do [[ -d "$TART_HOME/vms" ]] && break; sleep 1; done
  [[ -d "$TART_HOME/vms" ]] || { echo "Tart storage did not come up" >&2; exit 76; }
fi
"$TART" get "$MASTER" >/dev/null 2>&1 || { echo "master VM '$MASTER' not found" >&2; exit 76; }
ENV_JSON=$(python3 "$PY" env) || exit 1

ids=("$@")
typeset -A T_SHA T_FLOWS
for id in "${ids[@]}"; do
  info=$(python3 "$PY" task-info --id "$id") || exit 1
  T_SHA[$id]=$(print -r -- "$info" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["sha"])')
  T_FLOWS[$id]=$(print -r -- "$info" | python3 -I -c 'import json,sys; print(",".join(json.load(sys.stdin)["flows"]))')
done

# ---- host side: compile one test bundle per task commit and export the synthetic fixtures (no VM yet)
build_kit() {
  local id="$1" sha="$2" flows="$3" src="$REPO_ROOT" wt=""
  local head; head=$(git -C "$REPO_ROOT" rev-parse HEAD)
  if [[ "$head" != "$sha" || -n "$(git -C "$REPO_ROOT" status --porcelain --untracked-files=no)" ]]; then
    wt="$Q/worktrees/${sha:0:12}"
    rm -rf "$wt"; mkdir -p "$Q/worktrees"
    git -C "$REPO_ROOT" worktree add --detach "$wt" "$sha" >/dev/null 2>&1 || return 1
    src="$wt"
  fi
  local K="$BD/kits/$id/kit"
  mkdir -p "$K/app" "$K/repo/scripts" "$K/repo/Sources/SpinLabApp" "$K/repo/docs/architecture/spinlab"
  "$src/scripts/gui_validation/build_test_bundle.sh" "$K/app" >/dev/null || return 1
  if [[ ",$flows," == *",sample_gallery,"* || ",$flows," == *",three_omega_batch_screening,"* ]]; then
    (cd "$src" && SPINLAB_GALLERY_GUI_EXPORT_DIR="$K/exp_gallery" SPINLAB_3W_BATCH_GUI_EXPORT_DIR="$K/exp_3w" \
      swift test --filter 'SampleGalleryTests|ThreeOmegaBatchOverviewTests' > "$BD/kits/$id/export.log" 2>&1) || return 1
  fi
  if [[ ",$flows," == *",three_omega_sample_result,"* ]]; then
    (cd "$src" && SPINLAB_3W_RESULT_GUI_EXPORT_DIR="$K/exp_3w_result" \
      swift test --filter resultWithoutChoosingRT > "$BD/kits/$id/export_result.log" 2>&1) || return 1
    [[ -d "$K/exp_3w_result" ]] || return 1
  fi
  cp -R "$src/scripts/gui_validation" "$K/repo/scripts/"
  cp -R "$src/Sources/SpinLabApp/config" "$K/repo/Sources/SpinLabApp/"
  cp -R "$src/docs/architecture/spinlab/rules" "$K/repo/docs/architecture/spinlab/"
  local exe="$K/app/SpinLabGUITest.app/Contents/MacOS/SpinLabGUITest"
  local bfp; bfp=$(shasum -a 256 "$exe" | awk '{print $1}')
  print -r -- "{\"bundle_fp\": \"$bfp\", \"sha\": \"$sha\"}" > "$BD/kits/$id/kit_meta.json"
  COPYFILE_DISABLE=1 tar czf "$SHARE/$id.tgz" -C "$BD/kits/$id" kit || return 1
  [[ -n "$wt" ]] && git -C "$REPO_ROOT" worktree remove --force "$wt" >/dev/null 2>&1
  return 0
}

T_BUILD0=$(date +%s)
typeset -A KIT_OK
for id in "${ids[@]}"; do
  if (( ABORTED )); then break; fi
  if build_kit "$id" "${T_SHA[$id]}" "${T_FLOWS[$id]}"; then KIT_OK[$id]=1; else echo "kit build failed for $id" >&2; fi
done
T_BUILD=$(( $(date +%s) - T_BUILD0 ))
cp "$HERE/tart_guest_task.sh" "$SHARE/"

# ---- VM: one clone for the whole batch
swap_used() { sysctl -n vm.swapusage | awk '{for(i=1;i<=NF;i++) if($i=="used") {v=$(i+2); sub("M","",v); print v}}'; }
system_profiler SPDisplaysDataType > "$METRICS/displays_before.txt" 2>/dev/null
SWAP_BEFORE=$(swap_used)
df -k "$TART_HOME" | tail -1 > "$METRICS/disk_before.txt"
VMPROCS_BEFORE=$(ps -axo comm | grep -c -E '/tart$|Virtualization\.VirtualMachine$')
"$HERE/tart_sampler.sh" "$METRICS/samples.csv" 2 & print $! > "$SAMPLER_PID_FILE"
T0=$(date +%s)
"$TART" delete "$VM" >/dev/null 2>&1 || true
"$TART" clone "$MASTER" "$VM" || exit 76
"$TART" run --no-graphics --dir "kit:${SHARE}:ro" --dir "out:$OUT" "$VM" > "$METRICS/tart_run.log" 2>&1 &
print $! > "$VM_PID_FILE"
BOOT_OK=0
for i in {1..180}; do
  kill -0 "$(cat "$VM_PID_FILE")" 2>/dev/null || break
  "$TART" exec "$VM" true >/dev/null 2>&1 && { BOOT_OK=1; break; }
  sleep 1
done
BOOT_S=$(( $(date +%s) - T0 ))
(( BOOT_OK )) || { echo "guest did not become ready" >&2; exit 76; }

FINALIZED=0; TASKS_S=0; RC_ALL=0
SHARE_IN_GUEST="/Volumes/My Shared Files"
for id in "${ids[@]}"; do
  (( ABORTED )) && break
  [[ -n "${KIT_OK[$id]:-}" ]] || { RC_ALL=1; continue; }
  # never run beside a host full test run
  if ! python3 "$PY" busy >/dev/null 2>&1; then echo "host busy: stopping the batch; remaining tasks stay queued" >&2; RC_ALL=1; break; fi
  python3 "$PY" task-status --id "$id" | grep -qx running || { echo "task $id no longer running (superseded?); skipped"; continue; }
  t1=$(date +%s)
  "$TART" exec "$VM" /bin/zsh "$SHARE_IN_GUEST/kit/tart_guest_task.sh" "$SHARE_IN_GUEST/kit/$id.tgz" \
    "$SHARE_IN_GUEST/out/$id" "${T_FLOWS[$id]}" "${T_SHA[$id]}" > "$METRICS/guest_$id.log" 2>&1
  GRC=$?
  TASKS_S=$(( TASKS_S + $(date +%s) - t1 ))
  res="$Q/evidence/$id-$BATCH"
  rm -rf "$res"; mv "$OUT/$id" "$res" 2>/dev/null || { mkdir -p "$res"; RC_ALL=1; }
  KMETA="$BD/kits/$id/kit_meta.json"
  python3 -I - "$res/meta.json" "$res/guest_meta.json" "$KMETA" "$ENV_JSON" <<'PY'
import json, sys
out, gm, km, env = sys.argv[1:5]
try:
    g = json.load(open(gm))
except Exception:
    g = {}
k = json.load(open(km))
json.dump({"guest_hv_vmm_present": g.get("hv_vmm_present"), "bundle_fp": k["bundle_fp"],
           "env": json.loads(env), "guest": g}, open(out, "w"), indent=2)
PY
  python3 "$PY" finalize --id "$id" --result-dir "$res" --guest-prefix "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("guest_prefix",""))' "$res/guest_meta.json")" || RC_ALL=1
  FINALIZED=$(( FINALIZED + 1 ))
  # test hook: simulate a host crash after N finished tasks (the runner is killed hard, nothing is cleaned up)
  if [[ -n "${SPINLAB_QUEUE_INJECT_CRASH_AFTER_TASKS:-}" && "$FINALIZED" -ge "$SPINLAB_QUEUE_INJECT_CRASH_AFTER_TASKS" ]]; then
    echo "INJECTED CRASH after $FINALIZED task(s)" >&2
    trap - EXIT
    kill -KILL "${SPINLAB_GUI_QUEUE_RUNNER_PID:-0}" 2>/dev/null
    kill -KILL $$
  fi
done

# ---- shut down, delete the clone, unmount, then measure what is left
T_TEST_END=$(date +%s)
"$TART" exec "$VM" /usr/bin/sudo -n /sbin/shutdown -h now >/dev/null 2>&1
for i in {1..90}; do kill -0 "$(cat "$VM_PID_FILE")" 2>/dev/null || break; sleep 1; done
SHUTDOWN_FORCED=0
if kill -0 "$(cat "$VM_PID_FILE")" 2>/dev/null; then SHUTDOWN_FORCED=1; "$TART" stop "$VM" >/dev/null 2>&1; fi
wait "$(cat "$VM_PID_FILE")" 2>/dev/null
rm -f "$VM_PID_FILE"
T_VM_END=$(date +%s)
stop_sampler
df -k "$TART_HOME" | tail -1 > "$METRICS/disk_peak.txt"
"$TART" delete "$VM" >/dev/null 2>&1
CLONE_LEFT=$("$TART" list 2>/dev/null | grep -c "$VM")
SWAP_AFTER=$(swap_used)
system_profiler SPDisplaysDataType > "$METRICS/displays_after.txt" 2>/dev/null
cmp -s "$METRICS/displays_before.txt" "$METRICS/displays_after.txt" && DISPLAY_DIFF=0 || DISPLAY_DIFF=1
VMPROCS_AFTER=$(ps -axo comm | grep -c -E '/tart$|Virtualization\.VirtualMachine$')
detach_if_attached
MOUNT_LEFT=0; [[ -d "$TART_HOME/vms" ]] && MOUNT_LEFT=1
mkdir -p "$Q/evidence/batch-$BATCH"
python3 -I - "$METRICS" "$Q/evidence/batch-$BATCH/batch_report.json" "$BATCH" "$T_BUILD" "$BOOT_S" "$TASKS_S" \
  "$(( T_VM_END - T0 ))" "$SWAP_BEFORE" "$SWAP_AFTER" "$DISPLAY_DIFF" "$VMPROCS_BEFORE" "$VMPROCS_AFTER" "$CLONE_LEFT" \
  "$MOUNT_LEFT" "$SHUTDOWN_FORCED" "$FINALIZED" "${#ids[@]}" "$ATTACHED_FILE" <<'PY'
import csv, json, os, sys
(m, out, batch, build_s, boot_s, tasks_s, vm_total_s, swap_b, swap_a, disp, p_b, p_a, clone_left, mount_left,
 forced, finalized, requested, _a) = sys.argv[1:19]
rows = []
try:
    with open(os.path.join(m, "samples.csv")) as f:
        rows = list(csv.DictReader(f))
except Exception:
    pass
def col(name, fn=float):
    vals = []
    for r in rows:
        try:
            vals.append(fn(r[name]))
        except Exception:
            pass
    return vals
free = col("mem_free_pct"); swap = col("swap_used_mb"); rss = col("tart_rss_mb"); cpu = col("tart_cpu_pct")
fronts = []
for r in rows:
    if not fronts or fronts[-1] != r.get("front"):
        fronts.append(r.get("front"))
json.dump({
    "batch_id": batch, "tasks_requested": int(requested), "tasks_finalized": int(finalized),
    "host_build_s": int(build_s), "vm_boot_s": int(boot_s), "tasks_total_s": int(tasks_s), "vm_total_s": int(vm_total_s),
    "samples": len(rows),
    "mem_free_pct_min": min(free) if free else None,
    "swap_used_mb_before": float(swap_b), "swap_used_mb_after": float(swap_a),
    "swap_delta_mb": float(swap_a) - float(swap_b), "swap_used_mb_peak": max(swap) if swap else None,
    "tart_rss_mb_peak": max(rss) if rss else None, "tart_cpu_pct_peak": max(cpu) if cpu else None,
    "host_display_changed": int(disp), "frontmost_app_changes": max(len(fronts) - 1, 0),
    "vm_processes_before": int(p_b), "vm_processes_after": int(p_a), "clone_left": int(clone_left),
    "image_still_mounted": int(mount_left), "shutdown_forced": int(forced),
}, open(out, "w"), indent=2)
PY
cp "$METRICS"/*.csv "$METRICS"/*.txt "$METRICS"/*.log "$Q/evidence/batch-$BATCH/" 2>/dev/null
echo "batch $BATCH finished: $FINALIZED/${#ids[@]} task(s) finalized; report in evidence/batch-$BATCH/batch_report.json"
(( RC_ALL == 0 && FINALIZED == ${#ids[@]} )) && exit 0 || exit 1
