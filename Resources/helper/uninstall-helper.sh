#!/bin/sh
# Removes the MacFanControl root helper. Fans return to automatic control.
#   sudo sh uninstall-helper.sh
set -u
LABEL="com.petrbytes.macfancontrol.helper"
[ "$(id -u)" -eq 0 ] || { echo "must run as root" >&2; exit 1; }
launchctl bootout "system/$LABEL" 2>/dev/null || true
rm -f "/Library/LaunchDaemons/$LABEL.plist" "/Library/PrivilegedHelperTools/$LABEL" "/var/run/$LABEL.sock"
echo "removed $LABEL"
