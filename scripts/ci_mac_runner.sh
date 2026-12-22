#!/usr/bin/env bash
# Prints which Mac runs the macOS jobs of Controls Contract Guard, as the JSON value for `runs-on`.
#   ci_mac_runner.sh <event> <head repository> <labels, one per line>
# A pull request from this repository runs on Jack's Mac (the self-hosted runner `spinlab-mac`), so it
# does not queue for a hosted Mac (issue #650). Everything else runs on a clean GitHub Mac: pushes to
# main, the daily and manual runs, a pull request from a fork (its code never runs on Jack's Mac by
# default), and a pull request labelled `github-mac` (for when Jack's Mac is off).
set -euo pipefail
event="${1:-}" head_repo="${2:-}" labels="${3:-}"
if [[ "$event" == pull_request && "$head_repo" == Jiaze-Li/SpinLab ]] && ! grep -qx github-mac <<< "$labels"; then
  echo '["self-hosted","spinlab-mac"]'
else
  echo '"macos-latest"'
fi
