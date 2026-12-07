#!/usr/bin/env bash
# Standard full-suite Swift test acceptance runner with external hang diagnostics.
# Preserves `swift test` arguments, parallelism, stdout/stderr, and exit status.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
cd "$repo_root"

exec python3 -u "$script_dir/swift_test_watchdog.py" -- swift test "$@"
