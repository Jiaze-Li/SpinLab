#!/bin/zsh
# Pre-flight checks before launching or driving SpinLabGUITest.app.
# Usage:
#   preflight.sh [--preset <empty|library|rt|3w|3w-batch>] [--require-mappings] [--check-screen-unlocked] [<SpinLabGUITest.app> <fixture-dir>]
set -euo pipefail

HERE="${0:A:h}"
. "$HERE/_safety.sh"
REPO_ROOT="$(gui_val_repo_root "$HERE")"

PRESET=""
REQUIRE_MAPPINGS=0
CHECK_SCREEN_ONLY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --preset)
      [[ $# -ge 2 ]] || { echo "usage: $0 [--preset <empty|library|rt|3w|3w-batch>] [--require-mappings] [--check-screen-unlocked] [<app> <fixture-dir>]" >&2; exit 2; }
      PRESET="$2"
      shift 2
      ;;
    --require-mappings)
      REQUIRE_MAPPINGS=1
      shift
      ;;
    --check-screen-unlocked)
      CHECK_SCREEN_ONLY=1
      shift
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

if [[ $# -ne 0 && $# -ne 2 ]]; then
  echo "usage: $0 [--preset <empty|library|rt|3w|3w-batch>] [<SpinLabGUITest.app> <fixture-dir>]" >&2
  exit 2
fi

# 1. GUI single-controller lock (must check before touching Cua daemon)
LOCK="$(gui_val_lock_path)"
if [[ -e "$LOCK" ]]; then
  OWNER=$(cat "$LOCK/run" 2>/dev/null || echo "owner unknown")
  echo "FAIL: GUI lock exists ($OWNER). Confirm no GUI run is active before removing: rm -rf '$LOCK'" >&2
  exit 1
fi

# 1b. Environment readiness: fail-closed if macOS screen is locked or no active console session (#537).
check_screen_unlocked() {
  python3 -I - <<'PY'
import plistlib, subprocess, sys

try:
    raw = subprocess.check_output(["ioreg", "-n", "Root", "-d1", "-a"], stderr=subprocess.PIPE, timeout=5)
    data = plistlib.loads(raw)
except Exception as exc:
    sys.stderr.write(f"FAIL: environment not ready (unable to query console lock state: {exc})\n")
    sys.exit(1)

users = data.get("IOConsoleUsers") if isinstance(data, dict) else None
if not isinstance(users, list) or not users:
    sys.stderr.write("FAIL: environment not ready (no active console session in IOConsoleUsers)\n")
    sys.exit(1)

console_users = [u for u in users if isinstance(u, dict) and u.get("kCGSSessionOnConsoleKey") is True]
if not console_users:
    sys.stderr.write("FAIL: environment not ready (console session not active; kCGSSessionOnConsoleKey != True)\n")
    sys.exit(1)

for u in console_users:
    if u.get("CGSSessionScreenIsLocked") is True:
        sys.stderr.write("FAIL: environment not ready (screen is locked; CGSSessionScreenIsLocked=True)\n")
        sys.exit(1)
    if u.get("kCGSSessionLoginDoneKey") is False:
        sys.stderr.write("FAIL: environment not ready (login not complete; kCGSSessionLoginDoneKey=False)\n")
        sys.exit(1)
PY
}

check_screen_unlocked || exit 1
if [[ $CHECK_SCREEN_ONLY -eq 1 ]]; then
  echo "PASS: environment ready (screen unlocked)"
  exit 0
fi

# 2. Ensure Cua Driver daemon is running (reuse live, start on demand via cua-driver itself)
run_with_timeout() {
  local timeout_sec="$1"
  shift
  python3 -I - "$timeout_sec" "$@" <<'PY'
import subprocess, sys

timeout = float(sys.argv[1])
cmd = sys.argv[2:]
try:
    proc = subprocess.run(cmd, timeout=timeout)
    sys.exit(proc.returncode)
except subprocess.TimeoutExpired:
    sys.stderr.write(f"TIMEOUT ({timeout:g}s): {' '.join(cmd)}\n")
    sys.exit(124)
PY
}

ensure_cua_daemon() {
  if run_with_timeout 2 cua-driver status >/dev/null 2>&1; then
    return 0
  fi

  if ! command -v cua-driver >/dev/null 2>&1; then
    echo "FAIL: cua-driver CLI not found on PATH" >&2
    return 1
  fi

  # Serialize concurrent preflight startups so two agents do not spawn duplicate daemons.
  local start_lock="$HOME/Library/Caches/spinlab-cua-start.lock"
  local lock_acquired=false
  local lock_deadline=$(( SECONDS + 8 ))
  while (( SECONDS < lock_deadline )); do
    if mkdir "$start_lock" 2>/dev/null; then
      print -r -- "$$" > "$start_lock/pid" 2>/dev/null || true
      lock_acquired=true
      break
    fi
    # Reclaim only if the lock holder process is confirmed dead.
    local holder_pid=""
    holder_pid=$(cat "$start_lock/pid" 2>/dev/null || true)
    if [[ -n "$holder_pid" ]] && ! kill -0 "$holder_pid" 2>/dev/null; then
      rm -rf "$start_lock" 2>/dev/null || true
      continue
    fi
    if run_with_timeout 2 cua-driver status >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.25
  done

  if [[ "$lock_acquired" != true ]]; then
    if run_with_timeout 2 cua-driver status >/dev/null 2>&1; then
      return 0
    fi
    echo "FAIL: timed out waiting for Cua startup lock ($start_lock)" >&2
    return 1
  fi

  cleanup_start_lock() {
    rm -rf "$start_lock" 2>/dev/null || true
  }

  # Double-check after acquiring lock: another preflight may have just started it.
  if run_with_timeout 2 cua-driver status >/dev/null 2>&1; then
    cleanup_start_lock
    return 0
  fi

  # Let cua-driver's own startup clear any stale socket/pid; no manual file deletion.
  nohup cua-driver serve </dev/null >/dev/null 2>&1 &

  local deadline=$(( SECONDS + 8 ))
  while (( SECONDS < deadline )); do
    if run_with_timeout 2 cua-driver status >/dev/null 2>&1; then
      cleanup_start_lock
      return 0
    fi
    sleep 0.5
  done

  cleanup_start_lock
  echo "FAIL: cua-driver daemon did not become ready within 8s" >&2
  run_with_timeout 2 cua-driver status >&2 || true
  return 1
}

ensure_cua_daemon || exit 1

# 3. Cua permissions (bounded timeout; never auto-modify TCC grants)
PERMS_JSON=$(run_with_timeout 5 cua-driver permissions status --json) || {
  echo "FAIL: cua-driver permissions status failed or timed out" >&2
  exit 1
}
print -r -- "$PERMS_JSON" | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
if not d.get("daemon_running", True):
    sys.stderr.write("FAIL: cua-driver daemon not running\n")
    sys.exit(1)
if not (d.get("accessibility") and d.get("screen_recording")):
    acc = d.get("accessibility")
    sr = d.get("screen_recording")
    sys.stderr.write(f"FAIL: Cua permissions missing (accessibility={acc}, screen_recording={sr})\n")
    sys.exit(1)
' || exit 1

# 3. Read-only production fingerprint check
"$HERE/prod_fingerprint.sh" >/dev/null || {
  echo "FAIL: production fingerprint check failed (fail-closed)" >&2
  exit 1
}

if [[ $# -eq 0 ]]; then
  echo "PASS: preflight (cua permissions + no active lock + production fingerprint readable)"
  exit 0
fi

APP="$1"
FX="$2"
[[ -x "$APP/Contents/MacOS/SpinLabGUITest" ]] || {
  echo "FAIL: no executable SpinLabGUITest at $APP" >&2
  exit 1
}

SAFE_FX=$(gui_val_assert_safe_dir "$FX" "$REPO_ROOT") || exit 1
for r in config library; do
  MARKER="$SAFE_FX/$r/.spinlab-isolated-test-root"
  [[ -f "$MARKER" && ! -L "$MARKER" ]] || {
    echo "FAIL: fixture marker missing or symlink: $MARKER" >&2
    exit 1
  }
  [[ "$(cat "$MARKER")" == "spinlab-isolated-test-root-v1" ]] || {
    echo "FAIL: invalid fixture marker body in $MARKER" >&2
    exit 1
  }
done

# Validate no symlinks inside fixture and check preset-specific requirements
SAFE_FX="$SAFE_FX" PRESET="$PRESET" REQUIRE_MAPPINGS="$REQUIRE_MAPPINGS" python3 -I - <<'PY'
import json, os, sys

fx = os.environ["SAFE_FX"]
preset = os.environ["PRESET"]
require_mappings = os.environ["REQUIRE_MAPPINGS"] == "1"

for root, dirs, files in os.walk(fx, followlinks=False):
    for name in dirs + files:
        p = os.path.join(root, name)
        if os.path.islink(p):
            sys.stderr.write(f"FAIL: symlink inside fixture: {p}\n")
            sys.exit(1)

rules_cfg = os.path.join(fx, "config", "rules_book.json")
if preset in ("library", "rt", "3w", "3w-batch") or os.path.exists(rules_cfg):
    if not os.path.isfile(rules_cfg):
        sys.stderr.write(f"FAIL: missing rules_book.json for preset '{preset}' at {rules_cfg}\n")
        sys.exit(1)
    with open(rules_cfg, "r", encoding="utf-8") as f:
        cfg = json.load(f)
    book_path = cfg.get("rulesBookPath", "")
    cfg_root = os.path.realpath(os.path.join(fx, "config"))
    if not book_path or not os.path.realpath(book_path).startswith(cfg_root + "/"):
        sys.stderr.write(f"FAIL: rulesBookPath escapes isolated config: {book_path}\n")
        sys.exit(1)
    for req in (
        "import_filters.json",
        "filename_tokenization.json",
        "sample_identification.json",
        "workflow.json",
        "library_import_rules.json",
    ):
        rp = os.path.join(book_path, req)
        if not os.path.isfile(rp):
            sys.stderr.write(f"FAIL: missing rules file {req} in {book_path}\n")
            sys.exit(1)
        with open(rp, "r", encoding="utf-8") as rf:
            json.load(rf)
    mappings_path = os.path.join(book_path, "measurement_mappings.json")
    if require_mappings or preset == "3w-batch" or os.path.exists(mappings_path):
        if not os.path.isfile(mappings_path):
            sys.stderr.write(
                f"FAIL: missing required mapping file measurement_mappings.json in {book_path}. "
                "Install or seed measurement_mappings.json in the fixture Rules Book before launching.\n"
            )
            sys.exit(1)
        try:
            with open(mappings_path, "r", encoding="utf-8") as mf:
                json.load(mf)
        except Exception as exc:
            sys.stderr.write(f"FAIL: invalid JSON in {mappings_path}: {exc}\n")
            sys.exit(1)

if preset == "3w-batch":
    pending_path = os.path.join(fx, "config", "pending_imports.json")
    if not os.path.isfile(pending_path):
        sys.stderr.write(f"FAIL: 3w-batch preset missing pending_imports.json at {pending_path}\n")
        sys.exit(1)
    with open(pending_path, "r", encoding="utf-8") as pf:
        pending_data = json.load(pf)
    if not isinstance(pending_data, list) or len(pending_data) < 1:
        sys.stderr.write("FAIL: 3w-batch pending_imports.json must be a non-empty list\n")
        sys.exit(1)

if preset in ("rt", "3w"):
    lib_root = os.path.realpath(os.path.join(fx, "library"))
    sidecars = []
    for root, _, files in os.walk(lib_root, followlinks=False):
        for fn in files:
            if fn.endswith(".spinlab.json"):
                sidecars.append(os.path.join(root, fn))
    if not sidecars:
        sys.stderr.write("FAIL: rt/3w preset missing .spinlab.json sidecar\n")
        sys.exit(1)
    for sc in sidecars:
        with open(sc, "r", encoding="utf-8") as sf:
            data = json.load(sf)
        src = data.get("sourceFilePath", "")
        if not src or os.path.islink(src) or not os.path.isfile(src):
            sys.stderr.write(f"FAIL: sidecar sourceFilePath missing or invalid: {src}\n")
            sys.exit(1)
        real_src = os.path.realpath(src)
        if not real_src.startswith(lib_root + "/"):
            sys.stderr.write(f"FAIL: sidecar sourceFilePath escapes isolated library ({lib_root}): {real_src}\n")
            sys.exit(1)
PY

# 4. Headless isolated selftest (inspect JSON report for sampleCount and readIssues)
SELFTEST_OUT=$("$HERE/selftest.sh" "$APP" "$SAFE_FX") || {
  echo "FAIL: isolated selftest failed for $APP on $SAFE_FX" >&2
  exit 1
}

SELFTEST_OUT="$SELFTEST_OUT" SAFE_FX="$SAFE_FX" PRESET="$PRESET" python3 -I - <<'PY'
import json, os, sys

raw = os.environ["SELFTEST_OUT"].strip()
fx = os.environ["SAFE_FX"]
preset = os.environ["PRESET"]

try:
    report = json.loads(raw)
except Exception as e:
    sys.stderr.write(f"FAIL: selftest returned invalid JSON: {e}\n{raw}\n")
    sys.exit(1)

expected_lib = os.path.realpath(os.path.join(fx, "library"))
eff_lib = os.path.realpath(report.get("effectiveRootPath", "")) if report.get("effectiveRootPath") else ""
if eff_lib != expected_lib:
    sys.stderr.write(f"FAIL: selftest effectiveRootPath mismatch: got {eff_lib}, expected {expected_lib}\n")
    sys.exit(1)

issues = report.get("readIssues") or []
if issues:
    sys.stderr.write(f"FAIL: selftest reported readIssues: {issues}\n")
    sys.exit(1)

sample_count = report.get("sampleCount", 0)
if preset in ("library", "rt", "3w", "3w-batch") and sample_count < 1:
    sys.stderr.write(f"FAIL: selftest sampleCount={sample_count} for preset '{preset}' (expected >= 1)\n")
    sys.exit(1)
PY

echo "PASS: preflight (cua permissions + no active lock + fixture valid + selftest passed)"
