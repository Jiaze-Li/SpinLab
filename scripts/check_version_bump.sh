#!/usr/bin/env bash
# Version rules from AGENTS.md, section "Versioning" (single source).
# A PR never edits the version file; it names the kind of bump, and main is bumped after the merge.
# Usage:
#   check_version_bump.sh <base-ref>        Version Guard for a PR (e.g. origin/main)
#   check_version_bump.sh --next <vX.Y.Z>   print the version main moves to for this PR
#                                           (prints nothing for a no-release PR)
# Environment (from the pull request):
#   PR_LABELS  newline- or comma-separated label names
#   PR_BODY    pull request description
set -euo pipefail
FILE="Sources/SpinLabCore/AppVersion.swift"
RULES="AGENTS.md section 'Versioning'"
LABELS="${PR_LABELS:-}"
BODY="${PR_BODY:-}"

extract() { sed -n 's/^[[:space:]]*\(package[[:space:]]\{1,\}\)\{0,1\}static let library = "v\([0-9]*\.[0-9]*\.[0-9]*\)".*/\2/p' | head -n 1; }
has_label() { printf '%s\n' "$LABELS" | tr ',' '\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | grep -Fxq "$1"; }

# Prints patch, minor or major from the "Version: <kind> - <why>" line, or "none" for a no-release PR.
bump_kind() {
  local vline kind reason
  vline="$(printf '%s\n' "$BODY" | grep -E '^[[:space:]]*Version:' | head -n 1 || true)"
  if has_label "no-release"; then
    if [[ -n "$vline" ]]; then
      echo "A no-release PR must not have a 'Version:' line; remove one of the two. See ${RULES}." >&2
      return 1
    fi
    echo none
    return 0
  fi
  kind="$(printf '%s' "$vline" | sed -nE 's/^[[:space:]]*Version:[[:space:]]*(patch|minor|major)([^[:alnum:]].*)?$/\1/p')"
  reason="$(printf '%s' "$vline" | sed -nE 's/^[[:space:]]*Version:[[:space:]]*(patch|minor|major)[[:space:]]*[-—:,.]*[[:space:]]*(.*)$/\2/p')"
  if [[ -z "$kind" || -z "${reason//[[:space:]]/}" ]]; then
    echo "PR description must contain a line 'Version: patch - <why>' (or minor / major), or the PR needs the 'no-release' label. See ${RULES}." >&2
    return 1
  fi
  if [[ "$kind" == "major" ]] && ! has_label "major-approved"; then
    echo "A major bump needs the 'major-approved' label. Only add it after Jack explicitly approved this major version. See ${RULES}." >&2
    return 1
  fi
  echo "$kind"
}

if [[ "${1:-}" == "--next" ]]; then
  CUR="${2:?usage: check_version_bump.sh --next <vX.Y.Z>}"
  CUR="${CUR#v}"
  [[ "$CUR" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Not a version: $2" >&2; exit 2; }
  KIND="$(bump_kind)"
  IFS=. read -r MAJ MIN PAT <<<"$CUR"
  case "$KIND" in
    none)  exit 0 ;;
    patch) echo "v${MAJ}.${MIN}.$((PAT + 1))" ;;
    minor) echo "v${MAJ}.$((MIN + 1)).0" ;;
    major) echo "v$((MAJ + 1)).0.0" ;;
  esac
  exit 0
fi

BASE_REF="${1:?usage: check_version_bump.sh <base-ref> | --next <vX.Y.Z>}"
NEW="$(extract < "$FILE")"
# The base may keep the version file elsewhere (it moved once); find it by name there.
BASE_FILE="$(git ls-tree -r --name-only "$BASE_REF" -- Sources | grep '/AppVersion\.swift$' || true)"
[[ "$(printf '%s' "$BASE_FILE" | grep -c .)" == 1 ]] || { echo "Expected one AppVersion.swift on ${BASE_REF}, found: ${BASE_FILE:-none}"; exit 2; }
OLD="$(git show "${BASE_REF}:${BASE_FILE}" | extract)"
[[ -n "$NEW" && -n "$OLD" ]] || { echo "Could not read version (new='$NEW' old='$OLD')"; exit 2; }

# 1. The version file is not edited in a PR: main is bumped after the merge, so open PRs never conflict on it.
if [[ "$NEW" != "$OLD" ]]; then
  echo "This PR changes the version (v${OLD} -> v${NEW}). Keep AppVersion.swift as on main; the version is bumped on main after the merge."
  echo "Name the kind of bump in the description instead ('Version: patch - <why>'). See ${RULES}."
  exit 1
fi

# 2. The description names the kind of bump, or the PR is no-release.
KIND="$(bump_kind)" || exit 1
if [[ "$KIND" == "none" ]]; then
  echo "OK: no-release PR, main stays at v${OLD}"
else
  echo "OK: ${KIND} bump; main moves from v${OLD} to $(bash "$0" --next "v${OLD}") after the merge"
fi
