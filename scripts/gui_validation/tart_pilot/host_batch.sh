#!/bin/zsh
# Host side: one disposable clone per batch, headless, measured, cleaned up.
# Pilot only (PR 536), not part of the formal acceptance flow.
# Usage: host_batch.sh <label> <step...>      steps: see guest_run.sh (offline smoke gallery 3w extra)
# Env: TART (tart binary), TART_HOME (VM storage, e.g. an APFS volume on the external disk),
#      WORKDIR (host scratch dir holding share/ from build_kit.sh; results land in WORKDIR/out and WORKDIR/batch_<label>).
# Needs a prepared VM named spinlab-master (see setup notes in guest_tcc.sh).
set -uo pipefail
LABEL="$1"; shift
HERE="${0:A:h}"; T="${TART:-tart}"; W="${WORKDIR:?set WORKDIR}"; R="$W/batch_$LABEL"; rm -rf "$R"; mkdir -p "$R"
VM="spinlab-run-$LABEL"
"$T" delete "$VM" >/dev/null 2>&1 || true
system_profiler SPDisplaysDataType > "$R/displays_before.txt"
sysctl -n vm.swapusage > "$R/swap_before.txt"
df -k "$TART_HOME" | tail -1 > "$R/disk_before.txt"
"$HERE/host_sampler.sh" "$R/samples.csv" 2 & SAMPLER=$!
T0=$(date +%s)
"$T" clone spinlab-master "$VM" || exit 1
rm -rf "$W/out/$LABEL"; mkdir -p "$W/out/$LABEL"
"$T" run --no-graphics --dir "kit:$W/share:ro" --dir "out:$W/out" "$VM" > "$R/tart_run.log" 2>&1 & RUNPID=$!
for i in {1..120}; do "$T" exec "$VM" true >/dev/null 2>&1 && break; sleep 1; done
T_BOOT=$(date +%s); print "boot_s=$(( T_BOOT - T0 ))" | tee "$R/times.txt"
"$T" exec "$VM" /bin/zsh "/Volumes/My Shared Files/kit/guest_run.sh" "/Volumes/My Shared Files/kit" "/Volumes/My Shared Files/out/$LABEL" "$@" > "$R/guest.log" 2>&1
T_TEST=$(date +%s); print "tests_s=$(( T_TEST - T_BOOT ))" | tee -a "$R/times.txt"
df -k "$TART_HOME" | tail -1 > "$R/disk_peak.txt"
"$T" exec "$VM" /usr/bin/sudo -n /sbin/shutdown -h now >/dev/null 2>&1
for i in {1..90}; do kill -0 $RUNPID 2>/dev/null || break; sleep 1; done
kill -0 $RUNPID 2>/dev/null && { print "shutdown_timeout -> tart stop" | tee -a "$R/times.txt"; "$T" stop "$VM"; }
wait $RUNPID 2>/dev/null
T_END=$(date +%s); print "shutdown_s=$(( T_END - T_TEST ))\ntotal_s=$(( T_END - T0 ))" | tee -a "$R/times.txt"
kill $SAMPLER 2>/dev/null; wait $SAMPLER 2>/dev/null
"$T" delete "$VM"
sysctl -n vm.swapusage > "$R/swap_after.txt"
df -k "$TART_HOME" | tail -1 > "$R/disk_after.txt"
system_profiler SPDisplaysDataType > "$R/displays_after.txt"
diff -q "$R/displays_before.txt" "$R/displays_after.txt" >/dev/null && print "display_diff=0" | tee -a "$R/times.txt" || print "display_diff=CHANGED" | tee -a "$R/times.txt"
print "leftover_procs=$(ps -axo comm | grep -c -E '/tart$|Virtualization\.VirtualMachine$')" | tee -a "$R/times.txt"
grep -h STEP "$W/out/$LABEL/guest_steps.log" 2>/dev/null
