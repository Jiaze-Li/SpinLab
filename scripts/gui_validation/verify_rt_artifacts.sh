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
for root, _, files in os.walk(cfg_dir, followlinks=False):
    for fn in files:
        if fn.endswith(".json") and ("vault" in fn.lower() or "pack" in fn.lower()):
            p = os.path.join(root, fn)
            try:
                with open(p, "r", encoding="utf-8") as f:
                    data = json.load(f)
                text = json.dumps(data)
                if '"RT"' in text or '"rt"' in text:
                    rt_packs += 1
            except Exception:
                pass

if rt_packs < 1:
    sys.stderr.write(f"FAIL: no persisted RT analysis pack found under {cfg_dir}\n")
    sys.exit(1)

print(f"PASS: verified persisted RT artifacts ({len(pngs)} png, {len(manifests)} manifest, {rt_packs} pack file(s))")
PY
