#!/usr/bin/env bash
# Tests for scripts/bump_version_after_merge.sh with a throwaway origin and a fake `gh`.
set -uo pipefail
# Private temporary folder, deleted when this script ends (scripts/test_files.py).
[[ -n "${SPINLAB_TEST_FILES:-}" ]] || exec python3 "$(dirname "$0")/test_files.py" -- bash "$0" "$@"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/spinlab.XXXXXXXX")"
trap 'rm -rf "$TMP"' EXIT
FILE="Sources/SpinLabCore/AppVersion.swift"

git init -q --bare "$TMP/origin.git"
git clone -q "$TMP/origin.git" "$TMP/work" 2>/dev/null
cd "$TMP/work"
git config user.email t@example.com
git config user.name t
git checkout -q -b main
mkdir -p scripts "$(dirname "$FILE")"
cp "$ROOT/scripts/check_version_bump.sh" "$ROOT/scripts/bump_version_after_merge.sh" scripts/
printf 'package enum AppVersion {\n    package static let library = "v7.0.16"\n}\n' > "$FILE"
git add -A && git commit -q -m base && git push -q origin main 2>/dev/null
git tag v7.0.16 && git push -q origin v7.0.16 2>/dev/null

# Fake gh: prints the PR JSON in $FAKE_PR for any commits/<sha>/pulls lookup.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
printf '%s' "${FAKE_PR:-[]}" | jq "${@: -1}"
GH
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH" GITHUB_REPOSITORY=o/r GH_TOKEN=x

fail=0
merge_change() { # simulate a merged PR: one commit on main that does not touch the version
  BEFORE_SHA="$(git rev-parse HEAD)"
  echo "$1" >> notes.txt && git add notes.txt && git commit -q -m "Merge pull request #$2" && git push -q origin main 2>/dev/null
  PUSHED_SHA="$(git rev-parse HEAD)"
}
run() { # run <name> <want-exit> <want-version-on-origin-main> <want-tag-or-empty>
  local name="$1" want="$2" wantver="$3" wanttag="$4" got ver
  PUSHED_SHA="$PUSHED_SHA" BEFORE_SHA="$BEFORE_SHA" bash scripts/bump_version_after_merge.sh > "$TMP/out" 2>&1
  got=$?
  git fetch -q origin main --tags 2>/dev/null
  ver="$(git show origin/main:"$FILE" | sed -n 's/.*library = "\(v[0-9.]*\)".*/\1/p')"
  if [[ "$got" == "$want" && "$ver" == "$wantver" ]] && { [[ -z "$wanttag" ]] || git rev-parse -q --verify "refs/tags/$wanttag" >/dev/null; }; then
    echo "ok   - $name"
  else
    echo "FAIL - $name (want exit $want $wantver $wanttag, got $got $ver)"; sed 's/^/       /' "$TMP/out"; fail=1
  fi
  git checkout -q main && git reset -q --hard origin/main
}
pr() { printf '[{"number":%s,"merged_at":"2026-12-12T00:00:00Z","base":{"ref":"main"},"labels":[%s],"body":%s}]' "$1" "$2" "$(jq -Rs . <<<"$3")"; }

merge_change a 1; export FAKE_PR="$(pr 1 '' 'Version: patch - fixes a crash')"
CAN_PUSH_MAIN=false run "no deploy key: fails, main unchanged" 1 v7.0.16 ""
export CAN_PUSH_MAIN=true
run "patch bumps main and tags it" 0 v7.0.17 v7.0.17
run "re-run for the same merge: no second bump" 0 v7.0.17 v7.0.17
PUSHED_SHA="$(git rev-parse origin/main)"; BEFORE_SHA="$(git rev-parse origin/main^)"
run "push of the bump commit: no second bump" 0 v7.0.17 v7.0.17
merge_change b 2; export FAKE_PR="$(pr 2 '' 'Version: minor - new export')"
run "minor resets patch" 0 v7.1.0 v7.1.0
merge_change c 3; export FAKE_PR="$(pr 3 '{"name":"no-release"}' 'docs only')"
run "no-release: no bump" 0 v7.1.0 ""
merge_change d 4; export FAKE_PR="$(pr 4 '' 'no version line')"
run "missing Version line: fails, main unchanged" 1 v7.1.0 ""
merge_change e 5; export FAKE_PR="$(pr 5 '' 'Version: major - new format')"
run "major without label: fails" 1 v7.1.0 ""
merge_change f 6; export FAKE_PR='[]'
run "push without a merged PR: tag only" 0 v7.1.0 ""
# A PR from before this change that bumped the version itself: tag, no second bump.
BEFORE_SHA="$(git rev-parse HEAD)"
sed -i.bak 's/v7.1.0/v7.1.1/' "$FILE" && rm -f "$FILE.bak" && git commit -qam "Merge pull request #7" && git push -q origin main 2>/dev/null
PUSHED_SHA="$(git rev-parse HEAD)"; export FAKE_PR="$(pr 7 '' 'Version: v7.1.1 - fixes a crash')"
run "PR that bumped itself: tag only" 0 v7.1.1 v7.1.1

# Two adjacent merges before either bump runs: both get their own release commit and tag.
merge_change g 8; BEFORE_8="$BEFORE_SHA"; PUSHED_8="$PUSHED_SHA"
merge_change h 9; BEFORE_9="$BEFORE_SHA"; PUSHED_9="$PUSHED_SHA"
export FAKE_PR="$(pr 8 '' 'Version: patch - first adjacent merge')"
PUSHED_SHA="$PUSHED_8" BEFORE_SHA="$BEFORE_8" run "adjacent merge #8 bumps first" 0 v7.1.2 v7.1.2
export FAKE_PR="$(pr 9 '' 'Version: patch - second adjacent merge')"
PUSHED_SHA="$PUSHED_9" BEFORE_SHA="$BEFORE_9" run "adjacent merge #9 bumps second" 0 v7.1.3 v7.1.3
RELEASE_LOG="$(git log --format='%an|%s' origin/main)"
if grep -qx 'SpinLab version bump|Release v7.1.2 (#8)' <<<"$RELEASE_LOG" \
  && grep -qx 'SpinLab version bump|Release v7.1.3 (#9)' <<<"$RELEASE_LOG"; then
  echo "ok   - adjacent merges keep both release commits"
else
  echo "FAIL - adjacent merges missing one or both release commits"; printf '%s\n' "$RELEASE_LOG" | sed 's/^/       /'; fail=1
fi

# Workflow guard (#1077): skip bot bump commits before job-level concurrency so a
# tag-only push cannot evict a queued release after two back-to-back merges.
if python3 - "$ROOT/.github/workflows/version-bump.yml" <<'PY'
import re
import sys

text = open(sys.argv[1], encoding="utf-8").read()
lines = text.splitlines()

errors = []
if any(re.match(r"^concurrency:", line) for line in lines):
    errors.append("top-level concurrency: found (moves bot pushes into the release queue)")

try:
    jobs_idx = next(i for i, line in enumerate(lines) if re.match(r"^jobs:", line))
    bump_idx = next(i for i in range(jobs_idx + 1, len(lines)) if re.match(r"^  bump:", lines[i]))
except StopIteration:
    errors.append("jobs.bump block not found")
else:
    bump_lines = []
    for line in lines[bump_idx + 1:]:
        if re.match(r"^  [A-Za-z0-9_-]+:", line) or re.match(r"^[A-Za-z0-9_-]+:", line):
            break
        bump_lines.append(line)
    bump_text = "\n".join(bump_lines)
    if "github.event.head_commit.author.name != 'SpinLab version bump'" not in bump_text:
        errors.append("jobs.bump missing if: guard skipping 'SpinLab version bump' author")
    if not re.search(
        r"(?ms)^    concurrency:\s*\n      group:\s*version-bump\s*\n      cancel-in-progress:\s*false\b",
        bump_text,
    ):
        errors.append("jobs.bump missing job-level concurrency (group: version-bump, cancel-in-progress: false)")

if errors:
    for err in errors:
        print(f"       {err}")
    sys.exit(1)
PY
then
  echo "ok   - version-bump.yml skips bot commits before job-level concurrency"
else
  echo "FAIL - version-bump.yml concurrency guard (#1077)"
  fail=1
fi
exit "$fail"
