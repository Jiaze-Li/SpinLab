# sourced by gui_validation scripts: path containment, symlink, and ownership checks.

gui_val_repo_root() {
  local here="${1:-${0:A:h}}"
  (cd "$here/../.." && pwd -P)
}

gui_val_lock_path() {
  print -r -- "$HOME/Library/Caches/spinlab-gui-validation.lock"
}

gui_val_default_work_root() {
  print -r -- "${SPINLAB_GUI_WORK_ROOT:-$HOME/Library/Caches/spinlab-gui-work}"
}

# Validate that <path> is an absolute, non-symlink path that does not equal,
# sit inside, or contain protected production/repo/home directories—including
# all real Library, backup, registry, vault, web repo, and Rules Book paths
# configured in Application Support (fail-closed if unreadable/corrupt).
# Prints the resolved canonical path on stdout; exits non-zero on refusal.
gui_val_assert_safe_dir() {
  local target="$1"
  local repo_root="$2"
  local here="${${(%):-%x}:A:h}"  # this file's folder; $0 is the function name here
  TARGET="$target" REPO_ROOT="$repo_root" HERE="$here" python3 -I - <<'PY'
import json, os, subprocess, sys

target = os.environ["TARGET"]
repo_root = os.path.realpath(os.environ["REPO_ROOT"])
here = os.environ["HERE"]

if not target:
    sys.stderr.write("refuse: empty directory path\n")
    sys.exit(1)

if not os.path.isabs(target):
    sys.stderr.write(f"refuse: path must be absolute: {target}\n")
    sys.exit(1)

norm = os.path.normpath(target)
if os.path.islink(norm):
    sys.stderr.write(f"refuse: target path is a symlink: {norm}\n")
    sys.exit(1)

# Check existing ancestor chain below system /private links for symlinks
probe = norm
while probe and probe != "/":
    if os.path.lexists(probe) and os.path.islink(probe):
        if probe not in ("/tmp", "/var"):
            sys.stderr.write(f"refuse: symlink in path component: {probe}\n")
            sys.exit(1)
    parent = os.path.dirname(probe)
    if parent == probe:
        break
    probe = parent

real = os.path.realpath(norm)
home_real = os.path.realpath(os.path.expanduser("~"))
if real == "/" or real == home_real:
    sys.stderr.write(f"refuse: unsafe root/home path: {real}\n")
    sys.exit(1)

sup = os.path.join(home_real, "Library", "Application Support")
protected = [
    os.path.realpath(os.path.join(sup, "SpinLab")),
    os.path.realpath(os.path.join(sup, "com.spinlab.app")),
    os.path.realpath(os.path.join(home_real, "Library", "Preferences", "com.spinlab.app.plist")),
    os.path.realpath("/Applications/SpinLab.app"),
    repo_root,
]

# Fail-closed discovery of all configured production paths (Library Root, backup,
# registry, Obsidian vault, web repo, Rules Book, bookmarks), matching prod_fingerprint.sh.
for app_dir in ("SpinLab", "com.spinlab.app"):
    settings_path = os.path.join(sup, app_dir, "library_settings.json")
    if os.path.lexists(settings_path):
        if not os.path.exists(settings_path):
            sys.stderr.write(f"refuse (fail-closed): dangling settings link: {settings_path}\n")
            sys.exit(1)
        try:
            with open(settings_path, "rb") as fh:
                d = json.load(fh)
            assert isinstance(d, dict)
        except Exception as e:
            sys.stderr.write(f"refuse (fail-closed): unreadable real settings {settings_path}: {e}\n")
            sys.exit(1)
        for k, v in d.items():
            if k.endswith("BookmarkData") and v is not None:
                try:
                    out = subprocess.run(
                        ["osascript", "-l", "JavaScript", os.path.join(here, "resolve_bookmark.js"), str(v)],
                        capture_output=True, text=True, timeout=30, check=True,
                    ).stdout.strip()
                    if not out.startswith("/"):
                        raise ValueError(out)
                    protected.append(os.path.realpath(out))
                except Exception as e:
                    sys.stderr.write(f"refuse (fail-closed): unresolvable bookmark {k} in {settings_path}: {e}\n")
                    sys.exit(1)
            if k.endswith("Path") and isinstance(v, str) and v:
                if not os.path.isabs(v):
                    sys.stderr.write(f"refuse (fail-closed): relative path {k} in {settings_path}\n")
                    sys.exit(1)
                protected.append(os.path.realpath(v))

    rules_path = os.path.join(sup, app_dir, "rules_book.json")
    if os.path.lexists(rules_path):
        if not os.path.exists(rules_path):
            sys.stderr.write(f"refuse (fail-closed): dangling rules_book link: {rules_path}\n")
            sys.exit(1)
        try:
            with open(rules_path, "rb") as fh:
                rd = json.load(fh)
            assert isinstance(rd, dict)
        except Exception as e:
            sys.stderr.write(f"refuse (fail-closed): unreadable real rules_book.json {rules_path}: {e}\n")
            sys.exit(1)
        rbp = rd.get("rulesBookPath")
        if isinstance(rbp, str) and rbp:
            if not os.path.isabs(rbp):
                sys.stderr.write(f"refuse (fail-closed): relative rulesBookPath in {rules_path}\n")
                sys.exit(1)
            protected.append(os.path.realpath(rbp))

for p in protected:
    if real == p or real.startswith(p + "/") or p.startswith(real + "/"):
        sys.stderr.write(f"refuse: path overlaps protected location ({p}): {real}\n")
        sys.exit(1)

print(real)
PY
}

# Validate that <dir> is an existing, non-symlink, safe directory owned by the
# harness (contains <marker> as a regular file) and contains no symlinks inside.
gui_val_assert_owned_dir() {
  local target="$1"
  local marker="$2"
  local repo_root="$3"
  local real
  real=$(gui_val_assert_safe_dir "$target" "$repo_root") || return 1
  REAL="$real" MARKER="$marker" python3 -I - <<'PY'
import os, sys

real = os.environ["REAL"]
marker = os.environ["MARKER"]

if not os.path.isdir(real) or os.path.islink(real):
    sys.stderr.write(f"refuse: not a regular directory: {real}\n")
    sys.exit(1)

marker_path = os.path.join(real, marker)
if not os.path.isfile(marker_path) or os.path.islink(marker_path):
    sys.stderr.write(f"refuse: missing harness ownership marker ({marker}) in {real}\n")
    sys.exit(1)

for root, dirs, files in os.walk(real, followlinks=False):
    for name in dirs + files:
        p = os.path.join(root, name)
        if os.path.islink(p):
            sys.stderr.write(f"refuse: symlink found inside owned directory: {p}\n")
            sys.exit(1)
PY
  print -r -- "$real"
}

# Terminate <pid> ONLY when both its process start time (ps -o lstart=) and
# executable path (ps -o comm=) match the recorded identity.
kill_verified_pid() {
  local pid="$1" expected_start="$2" expected_exe="$3"
  [[ -n "$pid" && -n "$expected_start" && -n "$expected_exe" ]] || return 0
  kill -0 "$pid" 2>/dev/null || return 0
  local cur_start cur_exe
  cur_start=$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/^ *//' || true)
  cur_exe=$(ps -o comm= -p "$pid" 2>/dev/null || true)
  if [[ "$cur_start" == "$expected_start" && "$cur_exe" == "$expected_exe" ]]; then
    kill "$pid" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
  else
    echo "WARN: skipped kill for pid $pid (identity mismatch: start='$cur_start' exe='$cur_exe')" >&2
    return 1
  fi
}

# Bottom-level execution guard. GUI input, host desktop apps and virtual displays are only allowed
# (a) inside a Tart guest (the hypervisor flag is set; the guest display is isolated from the host), or
# (b) on the host with an explicit authorization record written by Jack in ~/.config/spinlab/
#     (regular non-symlink file, owned by current user, 0600/0400 permissions, JSON with
#     authorized_by=="Jack", non-empty reason, ISO date/timestamp granted_at), named by
#     SPINLAB_HOST_GUI_AUTH_FILE. Every use is appended to "<record>.uses.log".
#     There is no default and no automatic fallback: every entry point (replay.sh,
#     run_session.sh, launch.sh, session_vd.sh create) calls this first, so retries and rework go through it too.
# Returns 0 when allowed; otherwise prints the reason and returns 77.
gui_val_require_guest_or_host_auth() {
  local what="${1:-host GUI}"
  local vmm
  vmm=$(/usr/sbin/sysctl -n kern.hv_vmm_present 2>/dev/null || echo 0)
  [[ "$vmm" == "1" ]] && return 0
  local rec="${SPINLAB_HOST_GUI_AUTH_FILE:-}"
  if [[ -z "$rec" ]]; then
    echo "refuse: $what on the host needs explicit authorization from Jack (not inside a Tart guest, SPINLAB_HOST_GUI_AUTH_FILE unset). Use scripts/gui_validation/gui_queue.py for the default Tart path." >&2
    return 77
  fi
  local real_rec
  real_rec=$(REC="$rec" python3 -I - <<'PY'
import json, os, re, sys

rec = os.environ["REC"]
if not os.path.isabs(rec):
    sys.stderr.write("refuse: host authorization path must be absolute\n")
    sys.exit(1)

trusted_raw = os.path.expanduser("~/.config/spinlab")
if not os.path.isdir(trusted_raw) or os.path.islink(trusted_raw):
    sys.stderr.write(f"refuse: trusted authorization directory missing or symlink: {trusted_raw}\n")
    sys.exit(1)
trusted_dir = os.path.realpath(trusted_raw)
dir_st = os.stat(trusted_dir)
if dir_st.st_uid != os.getuid() or (dir_st.st_mode & 0o022) != 0:
    sys.stderr.write(f"refuse: trusted authorization directory must be owned by user and not group/world writable: {trusted_dir}\n")
    sys.exit(1)

if not os.path.lexists(rec) or os.path.islink(rec) or not os.path.isfile(rec):
    sys.stderr.write(f"refuse: host authorization record must be a regular non-symlink file: {rec}\n")
    sys.exit(1)

real = os.path.realpath(rec)
if not real.startswith(trusted_dir + "/"):
    sys.stderr.write(f"refuse: host authorization record must live under {trusted_dir}: {real}\n")
    sys.exit(1)

st = os.stat(real)
if st.st_uid != os.getuid() or (st.st_mode & 0o077) != 0:
    sys.stderr.write(f"refuse: host authorization record must be owned by user with 0600/0400 permissions: {real}\n")
    sys.exit(1)

try:
    with open(real, "r", encoding="utf-8") as fh:
        d = json.load(fh)
except Exception as e:
    sys.stderr.write(f"refuse: unreadable host authorization record {real}: {e}\n")
    sys.exit(1)

if not isinstance(d, dict):
    sys.stderr.write("refuse: host authorization record must be a JSON object\n")
    sys.exit(1)

if d.get("authorized_by") != "Jack":
    sys.stderr.write("refuse: host authorization must have authorized_by == 'Jack'\n")
    sys.exit(1)

reason = d.get("reason")
if not isinstance(reason, str) or not reason.strip():
    sys.stderr.write("refuse: host authorization must have a non-empty reason\n")
    sys.exit(1)

granted_at = d.get("granted_at")
if not isinstance(granted_at, str) or not re.match(r"^\d{4}-\d{2}-\d{2}(T[0-9:.+-Z]+)?$", granted_at.strip()):
    sys.stderr.write("refuse: host authorization must have an ISO date/timestamp granted_at\n")
    sys.exit(1)

log_path = real + ".uses.log"
if os.path.islink(log_path):
    sys.stderr.write(f"refuse: host authorization log must not be a symlink: {log_path}\n")
    sys.exit(1)

print(real)
PY
) || { echo "refuse: $what: invalid host authorization record: $rec" >&2; return 77; }
  print -r -- "$(date -u +%Y-%m-%dT%H:%M:%SZ) $what pid=$$" >> "$real_rec.uses.log" 2>/dev/null || {
    echo "refuse: $what: cannot record authorization use" >&2; return 77; }
  return 0
}
