#!/usr/bin/env bash
# Signs an app bundle built from this checkout: the installed app and the isolated test app.
# Usage: sign_app_bundle.sh <bundle.app>
#
# macOS stores a privacy answer (for example Documents access) against the app's code identity. With the local
# certificate "SpinLab Local Signing" that identity is bundle id + certificate, so an answer survives rebuilds.
# An ad-hoc signature is a new identity on every build and macOS asks again; it is only used where the
# certificate does not exist. Signing also seals Info.plist, the executable and the resource bundles.
set -euo pipefail
[[ $# -eq 1 ]] || { echo "usage: $0 <bundle.app>" >&2; exit 2; }
CERTIFICATE="SpinLab Local Signing"
IDENTITY="-"
# Read the whole list first: with pipefail, grep -q closing the pipe early could look like "no certificate".
IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
if [[ "$IDENTITIES" == *"\"$CERTIFICATE\""* ]]; then
  IDENTITY="$CERTIFICATE"
else
  echo "note: no \"$CERTIFICATE\" certificate; ad-hoc signature, macOS will ask for permissions again after each build" >&2
fi
codesign --force --sign "$IDENTITY" "$1"
