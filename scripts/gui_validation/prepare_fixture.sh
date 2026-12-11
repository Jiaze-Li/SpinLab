#!/bin/zsh
# Create a synthetic isolated fixture (config + library roots with the marker
# required by docs/architecture/ISOLATED_LAUNCH.md).
#
# Usage:
#   prepare_fixture.sh <fixture-dir>                        (legacy empty mode)
#   prepare_fixture.sh --preset <empty|library|rt|3w> <fixture-dir>
#
# Target directory must not exist or must be empty.
set -euo pipefail

HERE="${0:A:h}"
. "$HERE/_safety.sh"
REPO_ROOT="$(gui_val_repo_root "$HERE")"

PRESET="empty"
if [[ $# -eq 1 ]]; then
  D="$1"
elif [[ $# -eq 3 && "$1" == "--preset" ]]; then
  PRESET="$2"
  D="$3"
else
  echo "usage: $0 [--preset <empty|library|rt|3w>] <fixture-dir>" >&2
  exit 2
fi

case "$PRESET" in
  empty|library|rt|3w) ;;
  *)
    echo "refuse: unknown preset '$PRESET' (expected: empty, library, rt, 3w)" >&2
    exit 2
    ;;
esac

if [[ "$D" != /* ]]; then
  D="$(cd "$(dirname "$D")" 2>/dev/null && pwd -P)/$(basename "$D")" || {
    echo "refuse: parent directory does not exist for relative path: $D" >&2
    exit 1
  }
fi

SAFE_D=$(gui_val_assert_safe_dir "$D" "$REPO_ROOT")

if [[ -e "$SAFE_D" && -n "$(ls -A "$SAFE_D" 2>/dev/null)" ]]; then
  echo "refuse: $SAFE_D not empty" >&2
  exit 1
fi

mkdir -p "$SAFE_D/config" "$SAFE_D/library"
for r in config library; do
  print -rn -- "spinlab-isolated-test-root-v1" > "$SAFE_D/$r/.spinlab-isolated-test-root"
done

if [[ "$PRESET" == "empty" ]]; then
  echo "$SAFE_D"
  exit 0
fi

# Seed现行 bundled Rules Book from current checkout (Sources/SpinLabApp/config/).
RULES_SRC="$REPO_ROOT/Sources/SpinLabApp/config"
RULES_DST="$SAFE_D/config/rules_book"
mkdir -p "$RULES_DST"

REQUIRED_RULES=(
  filename_tokenization.json
  import_filters.json
  library_import_rules.json
  sample_identification.json
  workflow.json
)

for f in "${REQUIRED_RULES[@]}"; do
  [[ -f "$RULES_SRC/$f" ]] || {
    echo "refuse: missing bundled rules file: $RULES_SRC/$f" >&2
    exit 1
  }
  cp "$RULES_SRC/$f" "$RULES_DST/$f"
done

SAFE_D="$SAFE_D" RULES_DST="$RULES_DST" PRESET="$PRESET" python3 -I - <<'PY'
import json, os

safe_d = os.environ["SAFE_D"]
rules_dst = os.environ["RULES_DST"]
preset = os.environ["PRESET"]

# 1. Configure isolated rules_book.json pointing inside $SAFE_D/config
rules_book_cfg = os.path.join(safe_d, "config", "rules_book.json")
with open(rules_book_cfg, "w", encoding="utf-8") as f:
    json.dump({"rulesBookPath": rules_dst}, f, indent=2)

# Validate all seeded rules JSON files
for fn in os.listdir(rules_dst):
    with open(os.path.join(rules_dst, fn), "r", encoding="utf-8") as f:
        json.load(f)

# 2. Seed deterministic synthetic Library batch + sample (PN99 / PN99|b|STO|111)
batch_id = "PN99"
sample_key = "PN99|b|STO|111"
batch_dir = os.path.join(safe_d, "library", "batches", "PN", batch_id)
sample_dir = os.path.join(batch_dir, "samples", sample_key)
os.makedirs(sample_dir, exist_ok=True)

now_iso = "2026-01-01T00:00:00Z"

batch_obj = {
    "id": batch_id,
    "displayName": batch_id,
    "sheetName": "STO",
    "metadata": {},
    "numericTags": {},
    "numericDisplay": {},
    "sampleKeys": [sample_key],
    "updatedAt": now_iso,
}
with open(os.path.join(batch_dir, "batch.json"), "w", encoding="utf-8") as f:
    json.dump(batch_obj, f, indent=2)

sample_obj = {
    "id": sample_key,
    "displayName": "PN99 b STO(111)",
    "batchId": batch_id,
    "substrateRaw": "STO(111)",
    "substrateDisplay": "STO(111)",
    "substrateTokens": ["STO", "111"],
    "substrateTags": ["STO", "111"],
    "metadata": {"device": "D1"},
    "orderedMetadata": [],
    "numericTags": {},
    "numericDisplay": {},
    "sourceSheetName": "STO",
    "sourceRowNumber": 1,
    "updatedAt": now_iso,
    "sampleUID": "smp_pn99_synth_001",
    "legacySampleKey": sample_key,
}
with open(os.path.join(sample_dir, "sample.json"), "w", encoding="utf-8") as f:
    json.dump(sample_obj, f, indent=2)

if preset == "rt":
    rt_dir = os.path.join(sample_dir, "measurements", "RT")
    os.makedirs(rt_dir, exist_ok=True)
    dat_name = "RT_PN99_ch1.dat"
    dat_path = os.path.join(rt_dir, dat_name)
    dat_content = (
        "[Header]\n"
        "FILEOPENTIME,01/01/2026\n\n"
        "[Data]\n"
        "Comment,Temperature (K),Bridge 1 Resistance (Ohms),Bridge 2 Resistance (Ohms),Bridge 3 Resistance (Ohms)\n"
        ",5.0,95.1,195.1,295.1\n"
        ",10.0,101.5,201.5,301.5\n"
        ",20.0,110.2,210.2,310.2\n"
        ",50.0,128.4,228.4,328.4\n"
    )
    with open(dat_path, "w", encoding="utf-8") as f:
        f.write(dat_content)

    sidecar_obj = {
        "version": 1,
        "workflow": "RT",
        "workflowDisplayName": "RT",
        "conditions": {"device": "D1", "temperature": "300K"},
        "channels": ["ch1"],
        "sourceFilePath": dat_path,
        "appliedAt": now_iso,
        "sampleKey": sample_key,
        "sampleUID": "smp_pn99_synth_001",
        "ruleSnapshot": {
            "ruleSetVersion": 1,
            "ruleSetFingerprint": "synthetic-p2-fixture",
            "appliedAt": now_iso,
            "fields": {
                "sampleID": {"value": batch_id, "source": "synthetic:fixture"},
                "conditions": {
                    "device": {"value": "D1", "source": "synthetic:fixture"},
                    "temperature": {"value": "300K", "source": "synthetic:fixture"},
                },
                "substrateTags": ["STO", "111"],
            },
        },
    }
    with open(dat_path + ".spinlab.json", "w", encoding="utf-8") as f:
        json.dump(sidecar_obj, f, indent=2)

if preset == "3w":
    import math

    device = "0deg"
    i_rms = 1.0e-3  # A; the loader derives it as mean(V1w / R_H)

    def rxx_of(t):  # metallic Rxx(T), ohm
        return 120.0 + 0.15 * t

    # Sidecars are written in the form the Condition Conversion (#407) produces.
    def sidecar(path, workflow, display, conditions, snap, channels=None):
        obj = {
            "version": 1,
            "workflow": workflow,
            "workflowDisplayName": display,
            "conditions": conditions,
            "sourceFilePath": path,
            "appliedAt": now_iso,
            "sampleKey": sample_key,
            "sampleUID": "smp_pn99_synth_001",
            "ruleSnapshot": {
                "ruleSetVersion": 1,
                "ruleSetFingerprint": "synthetic-3w-fixture",
                "appliedAt": now_iso,
                "fields": {
                    "sampleID": {"value": batch_id, "source": "synthetic:fixture"},
                    "conditions": {k: {"value": snap.get(k, v), "source": f"workflow:{workflow}.{k}"} for k, v in conditions.items()},
                    "substrateTags": ["STO", "111"],
                },
            },
        }
        if channels:
            obj["channels"] = channels
        with open(path + ".spinlab.json", "w", encoding="utf-8") as f:
            json.dump(obj, f, indent=2)

    # RT curve (PPMS .dat, channel ch1), wide enough to cover every 3w temperature.
    rt_dir = os.path.join(sample_dir, "measurements", "RT")
    os.makedirs(rt_dir, exist_ok=True)
    rt_path = os.path.join(rt_dir, "RT_PN99_0deg_ch1.dat")
    rows = ""
    for k in range(0, 63):
        t = 5.0 + 5.0 * k
        r = rxx_of(t)
        rows += f",{t:.1f},{r:.4f},{r + 100:.4f},{r + 200:.4f}\n"
    with open(rt_path, "w", encoding="utf-8") as f:
        f.write(
            "[Header]\nFILEOPENTIME,01/01/2026\n\n[Data]\n"
            "Comment,Temperature (K),Bridge 1 Resistance (Ohms),Bridge 2 Resistance (Ohms),Bridge 3 Resistance (Ohms)\n"
            + rows
        )
    # The rules book retires RT temperature as a filename condition; the sidecar carries the device only.
    sidecar(rt_path, "RT", "RT", {"device": device}, {}, channels=["ch1"])

    # Multi-temperature 3w field sweeps (Zurich LVM container: 2 header lines, "Tableau:", 11 tab columns).
    lvm_dir = os.path.join(sample_dir, "measurements", "3w")
    os.makedirs(lvm_dir, exist_ok=True)
    h_max = 5000.0  # Oe
    n = 41
    sweep = (
        [h_max - 2 * h_max * k / (n - 1) for k in range(n)]
        + [-h_max + 2 * h_max * k / (n - 1) for k in range(1, n)]
    )
    hc, width = 800.0, 300.0
    for t in (10, 30, 60, 100, 150, 200, 250, 300):
        rxx = rxx_of(t)
        a3 = 2.0e-6 * (1.0 + 0.5 * t / 300.0)  # V3w AHE amplitude, shifts with T so the scaling law has a slope
        out = ""
        for idx, h in enumerate(sweep):
            down = idx < n
            m = math.tanh((h + hc) / width) if down else math.tanh((h - hc) / width)
            v1 = i_rms * rxx
            v3 = a3 * m + 1.0e-9 * h / h_max
            out += "\t".join(f"{x:.9e}" for x in (h, v1, 0.0, v1, 0.0, v3, 0.0, v3, 0.0, v1 / i_rms, 317.3)) + "\n"
        path = os.path.join(lvm_dir, f"3w_PN99_0deg_T_{t} K.lvm")
        with open(path, "w", encoding="utf-8") as f:
            f.write("synthetic 3w fixture header\n\nTableau:\n" + out)
        sidecar(path, "3w", "3w", {"device": device, "temperature": f"{t}K"}, {"temperature": f"{t} K"})
# Library already converted by the one-time Condition Conversion (#407): the completion marker keeps its
# review sheet from covering the main window, so flows can reach the sidebar.
# Written LAST, after every sidecar exists and already carries ruleSnapshot.fields.conditions in the converted
# form, so the marker never precedes (or hides) sidecars that conversion would otherwise have to rewrite.
mig_dir = os.path.join(safe_d, "library", "_spinlab", "migrations")
os.makedirs(mig_dir, exist_ok=True)
with open(os.path.join(mig_dir, "workflow_declared_conditions.json"), "w", encoding="utf-8") as f:
    json.dump({"convertedAt": now_iso, "convertedSidecars": "0", "unchangedSidecars": "0"}, f, indent=2)
PY

echo "$SAFE_D"
