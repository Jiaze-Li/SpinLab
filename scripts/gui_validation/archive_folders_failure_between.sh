#!/bin/zsh
# Between the two launches of archive_folders_failure: with the settings folder still read-only, a command line set and
# remove must fail with a reason and leave the list unchanged; then the permissions are restored and one set succeeds.
# Usage: archive_folders_failure_between.sh <app> <fixture> <run-dir>
set -uo pipefail
APP="$1"; FX="$2"; RUN="$3"
OUT="$RUN/cli_between"; mkdir -p "$OUT"
cli=("$APP/Contents/MacOS/SpinLabGUITest" --spinlab-isolated-config "$FX/config" --spinlab-isolated-library "$FX/library" --inbox-agent archive-folders)
run() { local n="$1"; shift; "${cli[@]}" "$@" > "$OUT/$n.json" 2> "$OUT/$n.err"; print -r -- $? > "$OUT/$n.rc"; }
run failed_set set --prefix PT --folder "$FX/config/archive/PT_changed" --library "$FX/library"
run failed_remove remove --prefix PN --library "$FX/library"
run list_while_read_only list
chmod 0700 "$FX/config"
run control_set set --prefix SL --folder "$FX/config/archive/SL_folder" --library "$FX/library"
