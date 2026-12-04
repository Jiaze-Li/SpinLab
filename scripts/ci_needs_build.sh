#!/usr/bin/env bash
# Reads changed paths (one per line) on stdin. Prints "false" only when there is at least one
# path and every path is documentation (docs/** or a Markdown file in the repository root).
# Anything else, including an empty list, prints "true": when in doubt, run everything.
set -euo pipefail
count=0
while IFS= read -r path; do
  [[ -z "$path" ]] && continue
  count=$((count + 1))
  if [[ "$path" != docs/* ]] && ! [[ "$path" =~ ^[^/]+\.md$ ]]; then
    echo true
    exit 0
  fi
done
if [[ $count -eq 0 ]]; then echo true; else echo false; fi
