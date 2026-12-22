#!/usr/bin/env bash
# Usage: scripts/ci_needs_build.sh <base> <head>
# Prints "false" only when something changed between the two commits and every change is
# documentation (docs/**, specs/**, a Markdown file outside Sources, Tests and Resources) or the
# automatic version number in AppVersion.swift. Anything else, including no change and a comparison
# that fails, prints "true": when in doubt, run everything.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
base="$1"
head="$2"
needs() { echo true; exit 0; }

# The same comparison the local minimum check list uses.
version_only() {
  python3 -I - "$base" "$head" "$1" <<'PY'
import importlib.util
import sys
from importlib.machinery import SourceFileLoader

loader = SourceFileLoader("delivery_checks", "scripts/delivery_checks")
module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
sys.dont_write_bytecode = True
loader.exec_module(module)
sys.exit(0 if module.version_only(*sys.argv[1:]) else 1)
PY
}

files="$(git -c core.quotePath=false diff --name-only --no-renames "$base" "$head" 2>/dev/null)" || needs
[[ -n "$files" ]] || needs
while IFS= read -r path; do
  case "$path" in
    Sources/SpinLabCore/AppVersion.swift) version_only "$path" 2>/dev/null || needs ;;
    Sources/* | Tests/* | Resources/*) needs ;;
    docs/* | specs/* | *.md) ;;
    *) needs ;;
  esac
done <<< "$files"
echo false
