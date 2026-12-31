#!/bin/zsh
# Create a synthetic isolated fixture (config + library roots with the marker
# required by docs/architecture/ISOLATED_LAUNCH.md).
#
# Usage:
#   prepare_fixture.sh <fixture-dir>                        (empty V2 Library)
#   prepare_fixture.sh --preset <empty|library|3w-batch> [--export-dir <dir>] <fixture-dir>
#
# Target directory must not exist or must be empty.
set -euo pipefail

HERE="${0:A:h}"
. "$HERE/_safety.sh"
REPO_ROOT="$(gui_val_repo_root "$HERE")"

PRESET="empty"
EXPORT_DIR=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --preset)
      [[ $# -ge 2 ]] || { echo "usage: $0 [--preset <empty|library|3w-batch>] [--export-dir <dir>] <fixture-dir>" >&2; exit 2; }
      PRESET="$2"
      shift 2
      ;;
    --export-dir)
      [[ $# -ge 2 ]] || { echo "usage: $0 [--preset <empty|library|3w-batch>] [--export-dir <dir>] <fixture-dir>" >&2; exit 2; }
      EXPORT_DIR="$2"
      shift 2
      ;;
    -*)
      echo "unknown option: $1" >&2
      exit 2
      ;;
    *)
      break
      ;;
  esac
done

if [[ $# -ne 1 ]]; then
  echo "usage: $0 [--preset <empty|library|3w-batch>] [--export-dir <dir>] <fixture-dir>" >&2
  exit 2
fi
D="$1"

case "$PRESET" in
  empty|library|3w-batch) ;;
  *)
    echo "refuse: unknown preset '$PRESET' (expected: empty, library, 3w-batch)" >&2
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

if [[ "$PRESET" == "3w-batch" && -z "$EXPORT_DIR" ]]; then
  OWN_EXPORT_TMP=$(mktemp -d "${TMPDIR:-/tmp}/spinlab.XXXXXXXX")
  trap 'rm -rf "$OWN_EXPORT_TMP"' EXIT
  EXPORT_DIR="$OWN_EXPORT_TMP/3w_export"
  (cd "$REPO_ROOT" && SPINLAB_3W_BATCH_GUI_EXPORT_DIR="$EXPORT_DIR" swift test --filter ThreeOmegaBatchOverviewTests >/dev/null) || {
    echo "FAIL: failed to export 3w-batch fixture via ThreeOmegaBatchOverviewTests" >&2
    exit 1
  }
fi

# An exported fixture supplies the entire Library. Never seed PN99 into it.
if [[ -n "$EXPORT_DIR" ]]; then
  [[ "$PRESET" != empty ]] || { echo "refuse: empty preset takes no export" >&2; exit 2; }
  [[ "$EXPORT_DIR" == /* ]] || EXPORT_DIR="$PWD/$EXPORT_DIR"
  EXPORT_DIR=$(gui_val_assert_safe_dir "$EXPORT_DIR" "$REPO_ROOT")
  python3 -I - "$EXPORT_DIR" "$SAFE_D" "$PRESET" <<'PY'
import json, os, shutil, sys
from pathlib import Path

export, target = map(Path, sys.argv[1:3])
if not export.is_dir() or export == target or export in target.parents or target in export.parents:
    raise SystemExit("FAIL: export must be a separate directory")
for path in export.rglob("*"):
    if path.is_symlink() or not (path.is_file() or path.is_dir()):
        raise SystemExit("FAIL: export contains a link or special file")
library = export / "library" if sys.argv[3] == "3w-batch" else export
if (library / "batches").exists() or not all((library / "records" / name).is_dir() for name in ("batches", "samples")):
    raise SystemExit("FAIL: export must contain only a V2 Library layout")
if json.loads((library / "_spinlab/layout_version.json").read_text())["version"] != 2:
    raise SystemExit("FAIL: export must be a V2 Library")
shutil.copytree(library, target / "library", dirs_exist_ok=True, ignore=shutil.ignore_patterns(".spinlab-isolated-test-root"))
PY
else
  # The isolation marker makes the directory nonempty, so initialize the synthetic layout explicitly.
  mkdir -p "$SAFE_D/library/records/batches" "$SAFE_D/library/records/samples" "$SAFE_D/library/_spinlab"
  print -r -- '{"version":2}' > "$SAFE_D/library/_spinlab/layout_version.json"
fi

if [[ "$PRESET" == "empty" ]]; then
  echo "$SAFE_D"
  exit 0
fi

# Seed bundled Rules Book from current checkout (Sources/SpinLabApp/config/).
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

SAFE_D="$SAFE_D" RULES_DST="$RULES_DST" EXPORT_DIR="$EXPORT_DIR" python3 -I - <<'PY'
import json, os

safe_d = os.environ["SAFE_D"]
rules_dst = os.environ["RULES_DST"]


# 1. Configure isolated rules_book.json pointing inside $SAFE_D/config
rules_book_cfg = os.path.join(safe_d, "config", "rules_book.json")
with open(rules_book_cfg, "w", encoding="utf-8") as f:
    json.dump({"rulesBookPath": rules_dst}, f, indent=2)

# Validate all seeded rules JSON files
for fn in os.listdir(rules_dst):
    with open(os.path.join(rules_dst, fn), "r", encoding="utf-8") as f:
        json.load(f)

if os.environ["EXPORT_DIR"]:
    raise SystemExit(0)

# 2. Seed one synthetic Batch and Sample. The UID is the Sample folder name.
batch_id = "PN99"
sample_uid = "smp_00000000-0000-4000-a000-000000000099"
batch_dir = os.path.join(safe_d, "library", "records", "batches", batch_id)
sample_dir = os.path.join(safe_d, "library", "records", "samples", sample_uid)
os.makedirs(batch_dir, exist_ok=True)
os.makedirs(sample_dir, exist_ok=True)

now_iso = "2026-01-01T00:00:00Z"

batch_obj = {
    "id": batch_id,
    "displayName": batch_id,
    "sheetName": "STO",
    "metadata": {},
    "numericTags": {},
    "numericDisplay": {},
    "updatedAt": now_iso,
}
with open(os.path.join(batch_dir, "batch.json"), "w", encoding="utf-8") as f:
    json.dump(batch_obj, f, indent=2)

sample_obj = {
    "id": sample_uid,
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
    "sampleUID": sample_uid,
    "legacySampleKey": "PN99|b|STO|111",
}
with open(os.path.join(sample_dir, "sample.json"), "w", encoding="utf-8") as f:
    json.dump(sample_obj, f, indent=2)

PY

if [[ "$PRESET" == "3w-batch" ]]; then
  MAPPINGS_SRC="$REPO_ROOT/docs/architecture/spinlab/rules/measurement_mappings.default.json"
  [[ -f "$MAPPINGS_SRC" ]] || { echo "FAIL: missing $MAPPINGS_SRC" >&2; exit 1; }
  [[ -d "$EXPORT_DIR/library" ]] || { echo "FAIL: missing $EXPORT_DIR/library" >&2; exit 1; }
  [[ -d "$EXPORT_DIR/incoming_batch" ]] || { echo "FAIL: missing $EXPORT_DIR/incoming_batch" >&2; exit 1; }
  [[ -f "$EXPORT_DIR/pending_imports.json" ]] || { echo "FAIL: missing $EXPORT_DIR/pending_imports.json" >&2; exit 1; }

  cp "$MAPPINGS_SRC" "$RULES_DST/measurement_mappings.json"
  cp -R "$EXPORT_DIR/incoming_batch" "$SAFE_D/incoming_batch"

  SAFE_D="$SAFE_D" EXPORT_DIR="$EXPORT_DIR" python3 -I - <<'PY'
import json, os, re

safe_d = os.path.realpath(os.environ["SAFE_D"])
export_dir = os.path.realpath(os.environ["EXPORT_DIR"])
src_pending = os.path.join(export_dir, "pending_imports.json")
dst_pending = os.path.join(safe_d, "config", "pending_imports.json")
new_incoming = os.path.join(safe_d, "incoming_batch")

with open(src_pending, "r", encoding="utf-8") as f:
    data = json.load(f)

old_prefixes = set()
def find_prefixes(v):
    if isinstance(v, str):
        m = re.match(r"^(.*?)/incoming_batch(?:/|$)", v)
        if m:
            old_prefixes.add(m.group(1))
    elif isinstance(v, list):
        for x in v:
            find_prefixes(x)
    elif isinstance(v, dict):
        for x in v.values():
            find_prefixes(x)

find_prefixes(data)
if not old_prefixes:
    raise SystemExit("FAIL: no incoming_batch paths found in pending_imports.json")

old_incoming_list = [p.rstrip("/") + "/incoming_batch" for p in old_prefixes]

def rewrite(v):
    if isinstance(v, str):
        for old_inc in old_incoming_list:
            if old_inc in v:
                v = v.replace(old_inc, new_incoming)
        return v
    if isinstance(v, list):
        return [rewrite(x) for x in v]
    if isinstance(v, dict):
        return {k: rewrite(x) for k, x in v.items()}
    return v

rewritten = rewrite(data)
blob = json.dumps(rewritten)
for old_inc in old_incoming_list:
    if old_inc in blob:
        raise SystemExit(f"FAIL: pending_imports.json still contains old path {old_inc}")

with open(dst_pending, "w", encoding="utf-8") as f:
    json.dump(rewritten, f, indent=1, sort_keys=True)
PY
fi

echo "$SAFE_D"
