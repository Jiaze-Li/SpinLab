#!/bin/zsh
# Manage controlled, task-level GUI validation working directories outside the repo
# and outside volatile /tmp. Supports init, reset-fixture, new-run, and clean.
#
# Each `new-run` snapshots the task's base `fixture/` into `runs/<run-id>/fixture/`
# so concurrent or sequential runs never mutate the shared template fixture.
#
# Usage:
#   workspace.sh init <task-id> [--preset <empty|library|3w-batch>]
#   workspace.sh reset-fixture <task-id> --preset <empty|library|3w-batch>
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

# Acquire the single-controller GUI lock atomically for <callback>; refuse
# immediately if the lock is already held (eliminates TOCTOU races).
with_workspace_mutation_guard() {
  local work_dir="$1"
  shift
  local lock="$(gui_val_lock_path)"
  if ! mkdir "$lock" 2>/dev/null; then
    local owner
    owner=$(cat "$lock/run" 2>/dev/null || echo "owner unknown")
    echo "refuse: active GUI lock exists ($owner); cannot mutate or clean workspace while locked" >&2
    exit 1
  fi
  print -r -- "workspace-mutation:$work_dir" > "$lock/run"
  trap 'rm -rf "$lock"' EXIT INT TERM
  "$@"
  local rc=$?
  rm -rf "$lock"
  trap - EXIT INT TERM
  return $rc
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
      echo "usage: $0 init <task-id> [--preset <empty|library|3w-batch>]" >&2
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
      echo "usage: $0 reset-fixture <task-id> --preset <empty|library|3w-batch>" >&2
      exit 2
    }
    case "$2" in
      empty|library|3w-batch) PRESET="$2" ;;
      *) echo "unknown preset: $2" >&2; exit 2 ;;
    esac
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
      # Rewrite absolute paths inside cloned fixture configuration from template fixture to run fixture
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

pending = os.path.join(dst, "config", "pending_imports.json")
if os.path.isfile(pending):
    def relocate(value):
        if isinstance(value, str) and value.startswith(src + "/incoming_batch/"):
            return dst + value[len(src):]
        if isinstance(value, list):
            return [relocate(v) for v in value]
        if isinstance(value, dict):
            return {k: relocate(v) for k, v in value.items()}
        return value
    with open(pending, encoding="utf-8") as f:
        items = relocate(json.load(f))
    with open(pending, "w", encoding="utf-8") as f:
        json.dump(items, f, indent=2)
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
