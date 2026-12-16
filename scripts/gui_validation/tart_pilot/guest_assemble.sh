#!/bin/zsh
# Pilot only (PR 536), not part of the formal acceptance flow.
# Runs INSIDE the Tart guest. Assembles the two synthetic fixtures from the kit copied in by the host.
# Usage: guest_assemble.sh <kit-dir> <work-dir>
set -euo pipefail
K="${1:A}"; W="${2:A}"
G="$K/repo/scripts/gui_validation"
mkdir -p "$W"
# Sample gallery: library preset, synthetic batches replaced by the SampleGalleryTests export.
# A fixture stores its own absolute paths, so each consumer gets its own prepared copy (never cp -R a fixture).
for fx in fx_gallery fx_extra; do
  "$G/prepare_fixture.sh" --preset library "$W/$fx" >/dev/null
  rm -rf "$W/$fx/library/batches"
  cp -R "$K/exp_gallery/." "$W/$fx/library/"
done
# 3w batch screening: library preset + ThreeOmegaBatchOverviewTests export + default mapping book + pending imports.
"$G/prepare_fixture.sh" --preset library "$W/fx_3w" >/dev/null
rm -rf "$W/fx_3w/library/batches"
cp -R "$K/exp_3w/library/." "$W/fx_3w/library/"
cp "$K/repo/docs/architecture/spinlab/rules/measurement_mappings.default.json" "$W/fx_3w/config/rules_book/measurement_mappings.json"
cp -R "$K/exp_3w/incoming_batch" "$W/incoming_batch"
OLD="$(cat "$K/exp_3w/export_root.txt")" NEW="$W" SRC="$K/exp_3w/pending_imports.json" DST="$W/fx_3w/config/pending_imports.json" python3 -I - <<'PY'
import json, os
old = os.environ["OLD"].rstrip("/") + "/incoming_batch"
new = os.environ["NEW"].rstrip("/") + "/incoming_batch"
data = json.load(open(os.environ["SRC"]))
def fix(v):
    if isinstance(v, str): return v.replace(old, new)
    if isinstance(v, list): return [fix(x) for x in v]
    if isinstance(v, dict): return {k: fix(x) for k, x in v.items()}
    return v
data = fix(data)
blob = json.dumps(data)
assert old not in blob, "pending import paths not rewritten"
json.dump(data, open(os.environ["DST"], "w"), indent=1, sort_keys=True)
print("pending imports:", len(data))
PY
echo "$W"
