#!/bin/zsh
# Manage controlled, task-level GUI validation working directories outside the repo
# and outside volatile /tmp. Supports init, reset-fixture, new-run, and clean.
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
  [[ "$tid" =~ ^[A-Za-z0-9._-]+$ ]] || {
    echo "refuse: invalid task-id '$tid' (allowed: A-Za-z0-9._-)" >&2
    exit 2
  }
}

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
    if [[ "$owner" == "$work_dir/"* ]]; then
      echo "refuse: active GUI lock references this workspace ($owner)" >&2
      exit 1
    fi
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
    check_not_locked_to_dir "$SAFE_DIR"
    if [[ -e "$SAFE_DIR/fixture" ]]; then
      [[ ! -L "$SAFE_DIR/fixture" ]] || { echo "refuse: symlink fixture" >&2; exit 1; }
      rm -rf "$SAFE_DIR/fixture"
    fi
    "$HERE/prepare_fixture.sh" --preset "$PRESET" "$SAFE_DIR/fixture"
    ;;

  new-run)
    [[ $# -eq 0 ]] || { echo "usage: $0 new-run <task-id>" >&2; exit 2; }
    SAFE_DIR=$(gui_val_assert_owned_dir "$WORK_DIR" "$WORK_MARKER" "$REPO_ROOT")
    RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
    RUN_DIR="$SAFE_DIR/runs/$RUN_ID"
    mkdir -p "$RUN_DIR"
    echo "$RUN_DIR"
    ;;

  clean)
    [[ $# -eq 0 ]] || { echo "usage: $0 clean <task-id>" >&2; exit 2; }
    if [[ ! -e "$WORK_DIR" ]]; then
      echo "already clean: $WORK_DIR"
      exit 0
    fi
    SAFE_DIR=$(gui_val_assert_owned_dir "$WORK_DIR" "$WORK_MARKER" "$REPO_ROOT")
    check_not_locked_to_dir "$SAFE_DIR"
    rm -rf "$SAFE_DIR"
    echo "cleaned: $SAFE_DIR"
    ;;

  *)
    echo "unknown command: $CMD" >&2
    exit 2
    ;;
esac
