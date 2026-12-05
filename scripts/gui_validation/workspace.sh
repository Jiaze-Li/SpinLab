#!/bin/zsh
# Manage controlled, task-level GUI validation working directories outside the repo
# and outside volatile /tmp. Supports init, reset-fixture, new-run, and clean.
#
# Each `new-run` snapshots the task's base `fixture/` into `runs/<run-id>/fixture/`
# so concurrent or sequential runs never mutate the shared template fixture.
#
# Usage:
#   workspace.sh init <task-id> [--preset <empty|library|rt>]
#   workspace.sh reset-fixture <task-id> --preset <empty|library|rt>
#   workspace.sh new-run <task-id>
#   workspace.sh clean <task-id>
set -euo pipefail

HERE="${0:A:h}"
. "$HERE/_safety.sh"
REPO_ROOT="$(gui_val_repo_root "$HERE")"
WORK_MARKER=".spinlab-gui-work-root"

validate_task_id() {
  local tid="$1"
  [[ "$tid" != "." && "$tid" != ".." && "$tid" =~ ^[A-Za-z0-9._-]+$ ]] || {
    echo "refuse: invalid task-id '$tid' (allowed: A-Za-z0-9._-, excluding '.' and '..')" >&2
    exit 2
  }
}

# Run <callback> while holding the GUI lock if currently free (eliminating TOCTOU
# races with launch.sh), or after verifying any existing lock does not reference
# <work_dir> (fail-closed if unreadable).
with_workspace_mutation_guard() {
  local work_dir="$1"
  shift
  local lock="$(gui_val_lock_path)"
  if mkdir "$lock" 2>/dev/null; then
    print -r -- "workspace-mutation:$work_dir" > "$lock/run"
    trap 'rm -rf "$lock"' EXIT INT TERM
    "$@"
    local rc=$?
    rm -rf "$lock"
    trap - EXIT INT TERM
    return $rc
  else
    check_not_locked_to_dir "$work_dir"
    "$@"
  fi
}

# Refuse if the active GUI lock's run record, fixture path, or app path points
# inside <work_dir>, or if the lock/run record cannot be inspected (fail-closed).
check_not_locked_to_dir() {
  local work_dir="$1"
  local lock="$(gui_val_lock_path)"
  if [[ -e "$lock" ]]; then
    local owner
    owner=$(cat "$lock/run" 2>/dev/null || true)
    if [[ -z "$owner" ]]; then
      echo "refuse: active GUI lock exists with unknown owner; cannot verify workspace is unused" >&2
      exit 1
    fi
    OWNER="$owner" WORK_DIR="$work_dir" python3 -I - <<'PY'
import json, os, sys

owner = os.environ["OWNER"]
work_dir = os.path.realpath(os.environ["WORK_DIR"])

def overlaps(p):
    if not p:
        return False
    rp = os.path.realpath(p)
    return rp == work_dir or rp.startswith(work_dir + "/")

if overlaps(owner):
    sys.stderr.write(f"refuse: active GUI lock run record is inside workspace ({owner})\n")
    sys.exit(1)

if not os.path.isfile(owner):
    sys.stderr.write(f"refuse (fail-closed): active GUI lock run record unreadable ({owner})\n")
    sys.exit(1)

try:
    with open(owner, "r", encoding="utf-8") as f:
        rec = json.load(f)
except Exception as e:
    sys.stderr.write(f"refuse (fail-closed): corrupt active run record {owner}: {e}\n")
    sys.exit(1)

for key in ("fixture", "app"):
    val = rec.get(key, "")
    if overlaps(val):
        sys.stderr.write(f"refuse: active GUI lock {key} is inside workspace ({val})\n")
        sys.exit(1)
PY
  fi
}

[[ $# -ge 2 ]] || {
  echo "usage: $0 <init|reset-fixture|new-run|clean> <task-id> [options]" >&2
  exit 2
}

CMD="$1"
TASK_ID="$2"
shift 2
validate_task_id "$TASK_ID"

WORK_ROOT="$(gui_val_default_work_root)"
SAFE_ROOT=$(gui_val_assert_safe_dir "$WORK_ROOT" "$REPO_ROOT")
WORK_DIR="$SAFE_ROOT/$TASK_ID"

case "$CMD" in
  init)
    PRESET=""
    if [[ $# -eq 2 && "$1" == "--preset" ]]; then
      PRESET="$2"
    elif [[ $# -ne 0 ]]; then
      echo "usage: $0 init <task-id> [--preset <empty|library|rt>]" >&2
      exit 2
    fi
    SAFE_DIR=$(gui_val_assert_safe_dir "$WORK_DIR" "$REPO_ROOT")
    if [[ -e "$SAFE_DIR" ]]; then
      gui_val_assert_owned_dir "$SAFE_DIR" "$WORK_MARKER" "$REPO_ROOT" >/dev/null
    else
      mkdir -p "$SAFE_DIR/app" "$SAFE_DIR/runs"
      print -rn -- "spinlab-gui-work-v1" > "$SAFE_DIR/$WORK_MARKER"
    fi
    if [[ -n "$PRESET" && ! -e "$SAFE_DIR/fixture" ]]; then
      "$HERE/prepare_fixture.sh" --preset "$PRESET" "$SAFE_DIR/fixture" >/dev/null
    fi
    echo "$SAFE_DIR"
    ;;

  reset-fixture)
    [[ $# -eq 2 && "$1" == "--preset" ]] || {
      echo "usage: $0 reset-fixture <task-id> --preset <empty|library|rt>" >&2
      exit 2
    }
    PRESET="$2"
    SAFE_DIR=$(gui_val_assert_owned_dir "$WORK_DIR" "$WORK_MARKER" "$REPO_ROOT")
    _do_reset_fixture() {
      if [[ -e "$SAFE_DIR/fixture" ]]; then
        [[ ! -L "$SAFE_DIR/fixture" ]] || { echo "refuse: symlink fixture" >&2; exit 1; }
        rm -rf "$SAFE_DIR/fixture"
      fi
      "$HERE/prepare_fixture.sh" --preset "$PRESET" "$SAFE_DIR/fixture"
    }
    with_workspace_mutation_guard "$SAFE_DIR" _do_reset_fixture
    ;;

  new-run)
    [[ $# -eq 0 ]] || { echo "usage: $0 new-run <task-id>" >&2; exit 2; }
    SAFE_DIR=$(gui_val_assert_owned_dir "$WORK_DIR" "$WORK_MARKER" "$REPO_ROOT")
    RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
    RUN_DIR="$SAFE_DIR/runs/$RUN_ID"
    mkdir -p "$RUN_DIR"
    if [[ -d "$SAFE_DIR/fixture" && ! -L "$SAFE_DIR/fixture" ]]; then
      cp -R "$SAFE_DIR/fixture" "$RUN_DIR/fixture"
      # Rewrite absolute paths inside cloned fixture config/sidecars from template fixture to run fixture
      SRC_FX="$SAFE_DIR/fixture" DST_FX="$RUN_DIR/fixture" python3 -I - <<'PY'
import json, os

src = os.environ["SRC_FX"]
dst = os.environ["DST_FX"]

rules_cfg = os.path.join(dst, "config", "rules_book.json")
if os.path.isfile(rules_cfg):
    with open(rules_cfg, "r", encoding="utf-8") as f:
        d = json.load(f)
    if isinstance(d.get("rulesBookPath"), str) and d["rulesBookPath"].startswith(src):
        d["rulesBookPath"] = dst + d["rulesBookPath"][len(src):]
    with open(rules_cfg, "w", encoding="utf-8") as f:
        json.dump(d, f, indent=2)

for root, _, files in os.walk(os.path.join(dst, "library"), followlinks=False):
    for fn in files:
        if fn.endswith(".spinlab.json"):
            p = os.path.join(root, fn)
            with open(p, "r", encoding="utf-8") as f:
                sd = json.load(f)
            if isinstance(sd.get("sourceFilePath"), str) and sd["sourceFilePath"].startswith(src):
                sd["sourceFilePath"] = dst + sd["sourceFilePath"][len(src):]
            with open(p, "w", encoding="utf-8") as f:
                json.dump(sd, f, indent=2)
PY
    fi
    echo "$RUN_DIR"
    ;;

  clean)
    [[ $# -eq 0 ]] || { echo "usage: $0 clean <task-id>" >&2; exit 2; }
    if [[ ! -e "$WORK_DIR" ]]; then
      echo "already clean: $WORK_DIR"
      exit 0
    fi
    SAFE_DIR=$(gui_val_assert_owned_dir "$WORK_DIR" "$WORK_MARKER" "$REPO_ROOT")
    _do_clean() {
      rm -rf "$SAFE_DIR"
      echo "cleaned: $SAFE_DIR"
    }
    with_workspace_mutation_guard "$SAFE_DIR" _do_clean
    ;;

  *)
    echo "unknown command: $CMD" >&2
    exit 2
    ;;
esac
