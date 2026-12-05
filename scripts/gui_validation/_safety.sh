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
# sit inside, or contain protected production/repo/home directories.
# Prints the resolved canonical path on stdout; exits non-zero on refusal.
gui_val_assert_safe_dir() {
  local target="$1"
  local repo_root="$2"
  TARGET="$target" REPO_ROOT="$repo_root" python3 -I - <<'PY'
import os, sys

target = os.environ["TARGET"]
repo_root = os.path.realpath(os.environ["REPO_ROOT"])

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
        # Allow macOS standard /tmp -> private/tmp and /var -> private/var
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

protected = [
    os.path.realpath(os.path.expanduser("~/Library/Application Support/SpinLab")),
    os.path.realpath(os.path.expanduser("~/Library/Application Support/com.spinlab.app")),
    os.path.realpath("/Applications/SpinLab.app"),
    repo_root,
]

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
