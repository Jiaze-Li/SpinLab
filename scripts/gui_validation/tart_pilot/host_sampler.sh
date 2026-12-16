#!/bin/zsh
# Pilot only (PR 536), not part of the formal acceptance flow.
# Sample host load while a Tart VM runs. Usage: host_sampler.sh <out.csv> [interval_s]
# Columns: epoch, tart_cpu_pct (sum over tart/VZ processes), tart_rss_mb, mem_free_pct, swap_used_mb, frontmost_app
set -u
OUT="$1"; IV="${2:-2}"
print "epoch,tart_cpu_pct,tart_rss_mb,mem_free_pct,swap_used_mb,front" > "$OUT"
while :; do
  read cpu rss <<<"$(ps -axo pcpu=,rss=,comm= | awk '/(\/tart$|Virtualization\.VirtualMachine)/ {c+=$1; r+=$2} END {printf "%.1f %.0f", c, r/1024}')"
  free=$(memory_pressure 2>/dev/null | awk -F': ' '/free percentage/ {gsub("%","",$2); print $2}')
  swap=$(sysctl -n vm.swapusage | awk '{for(i=1;i<=NF;i++) if($i=="used") {v=$(i+2); sub("M","",v); print v}}')
  front=$(lsappinfo info -only name "$(lsappinfo front)" 2>/dev/null | head -1 | sed -E 's/^"([^"]*)".*/\1/' | tr -d ",")
  print "$(date +%s),$cpu,$rss,$free,$swap,$front" >> "$OUT"
  sleep "$IV"
done
