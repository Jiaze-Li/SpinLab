#!/bin/zsh
# Verify on-disk persistence artifacts produced by rt_workflow_flow.js inside
# an isolated fixture (chart PNG + manifest JSON in library/, AnalysisPack in config/).
# Usage: verify_rt_artifacts.sh <fixture-dir>
set -euo pipefail

HERE="${0:A:h}"
. "$HERE/_safety.sh"
REPO_ROOT="$(gui_val_repo_root "$HERE")"

[[ $# -eq 1 ]] || { echo "usage: $0 <fixture-dir>" >&2; exit 2; }
SAFE_FX=$(gui_val_assert_safe_dir "$1" "$REPO_ROOT")

SAFE_FX="$SAFE_FX" python3 -I - <<'PY'
import json, os, sys

fx = os.environ["SAFE_FX"]
lib_dir = os.path.join(fx, "library")
cfg_dir = os.path.join(fx, "config")

pngs = []
manifests = []
for root, _, files in os.walk(lib_dir, followlinks=False):
    for fn in files:
        p = os.path.join(root, fn)
        if fn.endswith(".png") and os.path.getsize(p) > 0:
            pngs.append(p)
        elif fn.endswith(".manifest.json"):
            with open(p, "r", encoding="utf-8") as f:
                json.load(f)
            manifests.append(p)

if not pngs:
    sys.stderr.write(f"FAIL: no non-empty saved chart .png found under {lib_dir}\n")
    sys.exit(1)
if not manifests:
    sys.stderr.write(f"FAIL: no valid .manifest.json found under {lib_dir}\n")
    sys.exit(1)

rt_packs = 0
packs_dir = os.path.join(lib_dir, "_spinlab", "analysis_packs", "RT")
if os.path.isdir(packs_dir):
    for fn in os.listdir(packs_dir):
        if fn.endswith(".json"):
            p = os.path.join(packs_dir, fn)
            with open(p, "r", encoding="utf-8") as f:
                data = json.load(f)
            if isinstance(data, dict) and data.get("workflowID", "").upper() == "RT":
                rt_packs += 1

if rt_packs < 1:
    sys.stderr.write(f"FAIL: no persisted RT analysis pack found under {packs_dir}\n")
    sys.exit(1)

print(f"PASS: verified persisted RT artifacts ({len(pngs)} png, {len(manifests)} manifest, {rt_packs} RT pack(s))")
PY
