#!/bin/sh
# Installs the Halcyon root helper as a launchd daemon.
# Run as root (the app does this through the macOS admin password dialog):
#   sudo sh install-helper.sh <path/to/halcyon-helper> <path/to/com.petrbytes.halcyon.helper.plist>
set -eu
LABEL="com.petrbytes.halcyon.helper"
HELPER_SRC="$1"
PLIST_SRC="$2"
HELPER_DST="/Library/PrivilegedHelperTools/$LABEL"
PLIST_DST="/Library/LaunchDaemons/$LABEL.plist"

[ "$(id -u)" -eq 0 ] || { echo "must run as root" >&2; exit 1; }

# Remove the helper of the app's previous name (MacFanControl), so two helpers never
# fight over the fans. Stopping it hands any fan it held back to macOS.
for OLD in com.petrbytes.macfancontrol.helper; do
  launchctl bootout "system/$OLD" 2>/dev/null || true
  rm -f "/Library/LaunchDaemons/$OLD.plist" "/Library/PrivilegedHelperTools/$OLD" "/var/run/$OLD.sock"
done

# Stop an existing copy (it returns fans to automatic on exit) and wait until
# launchd has really let go of it; bootstrapping while it is still unloading fails.
launchctl bootout "system/$LABEL" 2>/dev/null || true
i=0
while launchctl print "system/$LABEL" >/dev/null 2>&1 && [ $i -lt 50 ]; do
  sleep 0.1; i=$((i + 1))
done

mkdir -p /Library/PrivilegedHelperTools
rm -f "$HELPER_DST" "$PLIST_DST"
install -m 0755 -o root -g wheel "$HELPER_SRC" "$HELPER_DST"
install -m 0644 -o root -g wheel "$PLIST_SRC" "$PLIST_DST"

# `install` copies extended attributes, including the com.apple.quarantine flag that
# every downloaded file carries. launchd refuses to load a quarantined plist and
# reports only "Bootstrap failed: 5: Input/output error", so strip it from both files.
xattr -c "$HELPER_DST" 2>/dev/null || true
xattr -c "$PLIST_DST" 2>/dev/null || true
if xattr "$PLIST_DST" 2>/dev/null | grep -q com.apple.quarantine; then
  echo "could not clear the quarantine flag on $PLIST_DST" >&2; exit 1
fi
plutil -lint "$PLIST_DST" >/dev/null

# Apple Silicon refuses to run unsigned code; ad-hoc sign if needed.
codesign --verify "$HELPER_DST" 2>/dev/null || codesign --force -s - "$HELPER_DST"

# The service may have been disabled by an earlier uninstall; enable before loading.
launchctl enable "system/$LABEL" 2>/dev/null || true
if ! launchctl bootstrap system "$PLIST_DST" 2>/tmp/halcyon-bootstrap.err; then
  # One retry: a previous copy may still have been shutting down.
  sleep 1
  launchctl bootout "system/$LABEL" 2>/dev/null || true
  sleep 0.5
  if ! launchctl bootstrap system "$PLIST_DST" 2>/tmp/halcyon-bootstrap.err; then
    echo "launchctl bootstrap failed: $(cat /tmp/halcyon-bootstrap.err)" >&2
    rm -f /tmp/halcyon-bootstrap.err
    exit 1
  fi
fi
rm -f /tmp/halcyon-bootstrap.err
echo "installed $LABEL"
