#!/bin/sh
# Installs the MacFanControl root helper as a launchd daemon.
# Run as root (the app does this through the macOS admin password dialog):
#   sudo sh install-helper.sh <path/to/macfancontrol-helper> <path/to/com.petrbytes.macfancontrol.helper.plist>
set -eu
LABEL="com.petrbytes.macfancontrol.helper"
HELPER_SRC="$1"
PLIST_SRC="$2"
HELPER_DST="/Library/PrivilegedHelperTools/$LABEL"
PLIST_DST="/Library/LaunchDaemons/$LABEL.plist"

[ "$(id -u)" -eq 0 ] || { echo "must run as root" >&2; exit 1; }

# Stop an existing copy (it returns fans to automatic on exit).
launchctl bootout "system/$LABEL" 2>/dev/null || true

mkdir -p /Library/PrivilegedHelperTools
install -m 0755 -o root -g wheel "$HELPER_SRC" "$HELPER_DST"
install -m 0644 -o root -g wheel "$PLIST_SRC" "$PLIST_DST"
# Downloaded files carry a quarantine flag; launchd won't care, but clear it anyway.
xattr -c "$HELPER_DST" 2>/dev/null || true
# Apple Silicon refuses to run unsigned code; ad-hoc sign if needed.
codesign --verify "$HELPER_DST" 2>/dev/null || codesign --force -s - "$HELPER_DST"

launchctl bootstrap system "$PLIST_DST"
launchctl enable "system/$LABEL" 2>/dev/null || true
echo "installed $LABEL"
