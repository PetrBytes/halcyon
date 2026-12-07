#!/bin/sh
# Removes the Halcyon root helper. Fans return to automatic control.
#   sudo sh uninstall-helper.sh
set -u
LABEL="com.petrbytes.halcyon.helper"
[ "$(id -u)" -eq 0 ] || { echo "must run as root" >&2; exit 1; }
# Also removes the helper of the app's previous name (MacFanControl), if it is still there.
for L in "$LABEL" com.petrbytes.macfancontrol.helper; do
  launchctl bootout "system/$L" 2>/dev/null || true
  rm -f "/Library/LaunchDaemons/$L.plist" "/Library/PrivilegedHelperTools/$L" "/var/run/$L.sock"
done
echo "removed $LABEL"
