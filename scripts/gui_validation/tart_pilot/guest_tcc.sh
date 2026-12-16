#!/bin/zsh
# Pilot only (PR 536). Runs INSIDE the disposable guest (the Cirrus Labs base image ships with SIP disabled):
# pre-approves Cua Driver's own TCC services in the guest's system TCC database.
#
# One-time master setup used in the pilot (host commands, TART_HOME on an APFS volume):
#   tart clone ghcr.io/cirruslabs/macos-tahoe-base:latest spinlab-master
#   tart set spinlab-master --cpu 2 --memory 4096 --display 1440x900
#   tart run --no-graphics --dir kit:<share>:ro spinlab-master &
#   tart exec spinlab-master: untar CuaDriver.tgz into /Applications, link cua-driver into ~/.local/bin,
#     run this script, `brew install coreutils` (timeout), `/usr/bin/python3 -m pip install --user --upgrade pip`
#     and `... pip install --user pyobjc-framework-Cocoa` (focus_monitor.py).
#   macOS 26 also asks once whether Cua Driver may capture without the window picker. Approve it inside the
#     guest only: start `cua-driver permissions grant`, then `cua-driver permissions vnc shot/click` against the
#     guest's own Screen Sharing (127.0.0.1:5900, the image's default account) to press Allow.
#   Shut down with `sudo shutdown -h now` in the guest. Every batch then runs on a fresh clone (host_batch.sh).
set -euo pipefail
DB="/Library/Application Support/com.apple.TCC/TCC.db"
codesign -d -r- /Applications/CuaDriver.app 2>/dev/null | sed -n 's/^designated => //p' > /tmp/req.txt
csreq -r /tmp/req.txt -b /tmp/req.bin
HEX=$(xxd -p /tmp/req.bin | tr -d '\n')
for s in kTCCServiceAccessibility kTCCServiceScreenCapture kTCCServicePostEvent; do
  sudo -n sqlite3 "$DB" "insert or replace into access (service,client,client_type,auth_value,auth_reason,auth_version,csreq,flags) values ('$s','com.trycua.driver',0,2,4,1,X'$HEX',0);"
done
sudo -n sqlite3 "$DB" "select service,client,auth_value from access where client='com.trycua.driver';"
