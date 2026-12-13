#!/usr/bin/env bash
# After a PR merges into main: move AppVersion.swift by the kind its description names
# ("Version: patch|minor|major - <why>"), commit that on main and tag main with the version.
# Rules: AGENTS.md, section "Versioning". Run by .github/workflows/version-bump.yml.
# Environment:
#   PUSHED_SHA      the commit the push to main ended at
#   BEFORE_SHA      main before that push
#   GITHUB_REPOSITORY, GH_TOKEN   to look up the merged PR
#   CAN_PUSH_MAIN   "true" when the version-bump deploy key is set up (it may push to main)
set -euo pipefail
cd "$(dirname "$0")/.."
FILE="Sources/SpinLabCore/AppVersion.swift"
CHECK="scripts/check_version_bump.sh"
BOT_NAME="SpinLab version bump"
BOT_EMAIL="41898282+github-actions[bot]@users.noreply.github.com"

version_at() { git show "$1:$FILE" | sed -n 's/^[[:space:]]*\(package[[:space:]]\{1,\}\)\{0,1\}static let library = "\(v[0-9]*\.[0-9]*\.[0-9]*\)".*/\2/p' | head -n 1; }
tag_if_missing() {
  local v="$1" sha="$2"
  [[ -n "$v" ]] || { echo "version not found"; exit 1; }
  if git ls-remote --exit-code --tags origin "refs/tags/${v}" >/dev/null 2>&1; then
    echo "${v} already tagged"
  else
    git tag "$v" "$sha"
    git push -q origin "refs/tags/${v}"
    echo "tagged ${v}"
  fi
}

git fetch -q origin main

# The bump commit itself (and any other push that is not a merged PR) only needs its tag.
if [[ "$(git log -1 --format='%an' "$PUSHED_SHA")" == "$BOT_NAME" ]]; then
  echo "Bump commit: tag only."
  tag_if_missing "$(version_at "$PUSHED_SHA")" "$PUSHED_SHA"
  exit 0
fi
PR="$(gh api "repos/${GITHUB_REPOSITORY}/commits/${PUSHED_SHA}/pulls" --jq '[.[] | select(.merged_at != null and .base.ref == "main")] | first // empty')"
if [[ -z "$PR" ]]; then
  echo "No merged PR for ${PUSHED_SHA}: tag only."
  tag_if_missing "$(version_at "$PUSHED_SHA")" "$PUSHED_SHA"
  exit 0
fi
NUMBER="$(jq -r '.number' <<<"$PR")"
PR_LABELS="$(jq -r '[.labels[].name] | join(",")' <<<"$PR")"
PR_BODY="$(jq -r '.body // ""' <<<"$PR")"
export PR_LABELS PR_BODY

# A re-run for a merge that was already bumped must not bump again.
if git log --format='%an|%s' "${PUSHED_SHA}..origin/main" | grep -Eq "^${BOT_NAME}\|Release v[0-9.]+ \(#${NUMBER}\)$"; then
  echo "#${NUMBER} was already bumped on main."
  exit 0
fi

BEFORE="$(version_at "$BEFORE_SHA" 2>/dev/null || true)"
AFTER="$(version_at "$PUSHED_SHA")"
if [[ -n "$BEFORE" && "$BEFORE" != "$AFTER" ]]; then
  echo "#${NUMBER} changed the version itself (${BEFORE} -> ${AFTER}): tag only."
  tag_if_missing "$AFTER" "$PUSHED_SHA"
  exit 0
fi

if ! NEXT="$(bash "$CHECK" --next "$AFTER")"; then
  echo "::error::#${NUMBER} has no valid 'Version:' line, so main stays at ${AFTER}. See AGENTS.md section 'Versioning'."
  exit 1
fi
if [[ -z "$NEXT" ]]; then
  echo "#${NUMBER} is no-release: main stays at ${AFTER}."
  tag_if_missing "$AFTER" "$PUSHED_SHA"
  exit 0
fi
if [[ "${CAN_PUSH_MAIN:-}" != "true" ]]; then
  echo "::error::The version-bump deploy key is not set up, so main stays at ${AFTER} instead of ${NEXT} for #${NUMBER}. See AGENTS.md section 'Versioning'."
  exit 1
fi

# Bump from main as it is now (another merge may have landed); retry if main moves during the push.
for attempt in 1 2 3; do
  git fetch -q origin main
  git checkout -q -B version-bump origin/main
  CURRENT="$(version_at HEAD)"
  NEW="$(bash "$CHECK" --next "$CURRENT")"
  sed -i.bak -E "s/(static let library = \")v[0-9]+\.[0-9]+\.[0-9]+(\")/\1${NEW}\2/" "$FILE" && rm -f "$FILE.bak"
  grep -q "static let library = \"${NEW}\"" "$FILE" || { echo "could not write ${NEW} into ${FILE}"; exit 1; }
  git -c user.name="$BOT_NAME" -c user.email="$BOT_EMAIL" commit -q -m "Release ${NEW} (#${NUMBER})" -- "$FILE"
  if git push -q origin HEAD:refs/heads/main; then
    echo "main: ${CURRENT} -> ${NEW} for #${NUMBER}"
    tag_if_missing "$NEW" "$(git rev-parse HEAD)"
    exit 0
  fi
  echo "push attempt ${attempt} failed; retrying"
  sleep $((attempt * 5))
done
echo "::error::Could not push the bump to main after 3 attempts."
exit 1
