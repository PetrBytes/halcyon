#!/usr/bin/env bash
# UI screenshots on CI, so every change to the interface can be checked without a Mac at hand.
#
# Launches build/Halcyon.app once per shot (demo mode unless a shot says otherwise), captures
# the screen a few seconds after launch and saves JPEGs to ./shots, which the workflow
# publishes in ci-results/<branch>/shots/. CI runs it for commits whose message contains
# [shots]. Run scripts/build-release.sh first.
#
# Besides every page of the main window, the menu bar panel and the widget overlay, it checks
# that the main window comes back whole after it was closed and after it was hidden at launch,
# and the blank-window case (two warning banners). The hooks that click and close things live
# in DebugHooks.swift. For layout problems, scripts/ui-snapshot.sh ([ui]) dumps the view tree.
set -uo pipefail

cd "$(dirname "$0")/.."
EXE="$PWD/build/Halcyon.app/Contents/MacOS/Halcyon"
OUT="$PWD/shots"
LOG="$OUT/shots.log"
DOMAIN="com.petrbytes.halcyon"
LEGACY="com.petrbytes.macfancontrol"

[[ -x "$EXE" ]] || { echo "error: $EXE not found; run scripts/build-release.sh first" >&2; exit 1; }
rm -rf "$OUT" && mkdir -p "$OUT"

# Fresh preferences for every shot: nothing to migrate, no update check.
reset_prefs() {
  defaults delete "$DOMAIN" >/dev/null 2>&1 || true
  defaults delete "$LEGACY" >/dev/null 2>&1 || true
  defaults write "$DOMAIN" migratedFromMacFanControl -bool true
  defaults write "$DOMAIN" checkForUpdatesAutomatically -bool false
}
pref() { defaults write "$DOMAIN" "$@"; }

# shot NAME "SECONDS..." [VAR=value...]
# Launches Halcyon with the given environment and captures the screen at each time (whole
# seconds after launch): NAME.jpg for one time, NAME-1.jpg, NAME-2.jpg... for several.
# If CHECK is set, that shell command runs (and is logged) at each time too, while the app runs.
shot() {
  local name="$1" times="$2"; shift 2
  local count n=0 elapsed=0 file pid
  count=$(wc -w <<< "$times" | tr -d ' ')
  echo "== $name: $*" >> "$LOG"
  env "$@" "$EXE" >> "$LOG" 2>&1 &
  pid=$!
  for t in $times; do
    sleep "$((t - elapsed))"
    elapsed=$t
    n=$((n + 1))
    file="$name"; [[ "$count" -gt 1 ]] && file="$name-$n"
    if ! kill -0 "$pid" 2>/dev/null; then
      echo "!! $name: Halcyon quit or crashed before the shot at ${t}s" >> "$LOG"
      break
    fi
    if [[ -n "${CHECK:-}" ]]; then
      echo "-- $name at ${t}s: $CHECK" >> "$LOG"
      bash -c "$CHECK" >> "$LOG" 2>&1
    fi
    if screencapture -x "$OUT/$file.png"; then
      sips -s format jpeg -s formatOptions 72 --resampleWidth 1400 "$OUT/$file.png" \
        --out "$OUT/$file.jpg" >/dev/null && rm -f "$OUT/$file.png"
    else
      echo "!! $name: screencapture failed" >> "$LOG"
    fi
  done
  kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  sleep 1
}

MOCK=HALCYON_MOCK=1
FRONT=HALCYON_DEBUG_ACTIVATE=1

# Every page of the main window.
for page in fans curves sensors activity widgets keepAwake clipboard quickMenu pcLink general appearance menuBar profiles safety updates about; do
  reset_prefs
  shot "window-$page" "6" $MOCK $FRONT "HALCYON_START_PAGE=$page"
done

# A few pages in dark mode.
for page in fans activity; do
  reset_prefs; pref appearance dark
  shot "dark-$page" "6" $MOCK $FRONT "HALCYON_START_PAGE=$page"
done

# The other themes must look like one app too: a few pages and the panel under Midnight, and
# the Activity page under the System theme in light mode.
for page in activity widgets fans; do
  reset_prefs; pref theme midnight
  shot "theme-midnight-$page" "6" $MOCK $FRONT "HALCYON_START_PAGE=$page"
done
reset_prefs; pref theme midnight; pref showWindowAtLaunch -bool false; pref panel.tab system
shot "theme-midnight-panel" "6" $MOCK HALCYON_DEBUG_OPEN_PANEL=1
reset_prefs; pref theme system; pref appearance light
shot "theme-system-activity" "6" $MOCK $FRONT "HALCYON_START_PAGE=activity"

# The menu bar panel, one shot per tab, with the main window hidden at launch.
for tab in fans system disks awake; do
  reset_prefs; pref showWindowAtLaunch -bool false; pref panel.tab "$tab"
  shot "panel-$tab" "6" $MOCK HALCYON_DEBUG_OPEN_PANEL=1
done

# Keep Awake on (it starts with the app): the panel's switch, and the sun in the menu bar.
reset_prefs; pref showWindowAtLaunch -bool false; pref panel.tab awake
pref keepAwake.startAtLaunch -bool true; pref keepAwake.durationMinutes -int 60
# With the lid closed on and no helper on the runner: the note with "Install helper" shows.
pref keepAwake.lidClosed -bool true
# The power assertions must name "Halcyon Keep Awake" while it runs: system sleep, display
# sleep, and the user activity that holds off the screen saver and the idle lock.
CHECK='pmset -g assertions | grep -i "halcyon"'
shot "panel-awake-on" "6" $MOCK HALCYON_DEBUG_OPEN_PANEL=1
CHECK=""

# The widget overlay.
reset_prefs; pref showWindowAtLaunch -bool false
shot "hud" "6" $MOCK HALCYON_DEBUG_HUD=1

# The system widgets one at a time with every feature on, with a made-up battery, drive health
# and brightness (the runner has none of them).
for w in system network power disk displays; do
  reset_prefs; pref showWindowAtLaunch -bool false
  shot "hud-$w" "9" $MOCK HALCYON_DEBUG_HUD=1 HALCYON_DEBUG_DEMO_METRICS=1 "HALCYON_DEBUG_HUD_WIDGETS=halcyon.$w"
done
# Some of them on the Widgets page, where their buttons and sliders work.
for w in disk network displays; do
  reset_prefs
  shot "window-widget-$w" "7" $MOCK $FRONT HALCYON_START_PAGE=widgets HALCYON_DEBUG_DEMO_METRICS=1 "HALCYON_DEBUG_WIDGET=halcyon.$w"
done

# Closing and reopening. Each shot: before (2 s) and after (8 s) the window is closed at 3 s
# and opened again at 5 s. Both must show a whole window afterwards.
reset_prefs
shot "reopen-after-close" "2 8" $MOCK $FRONT HALCYON_DEBUG_REOPEN=1
reset_prefs; pref showWindowAtLaunch -bool false
shot "reopen-hidden-at-launch" "2 8" $MOCK HALCYON_DEBUG_REOPEN=1

# Hiding from the Dock. "Hide from the Dock" is turned on at 3 s with the window open, the
# window is closed at 5 s and opened again at 7 s. Halcyon must not crash, and the log's DOCK
# lines must never say NO WAY BACK IN (no Dock icon and no menu bar icon).
reset_prefs
shot "dock-hide" "2 4 8" $MOCK $FRONT HALCYON_DEBUG_DOCK=1 HALCYON_START_PAGE=menuBar
reset_prefs; pref showMenuBarIcon -bool false
shot "dock-hide-no-menu-bar-icon" "2 4 8" $MOCK $FRONT HALCYON_DEBUG_DOCK=1 HALCYON_START_PAGE=menuBar
# Launched again with both already set, as after the crash in v0.3.0.
reset_prefs; pref hideFromDock -bool true
shot "dock-hidden-at-launch" "2 8" $MOCK $FRONT HALCYON_DEBUG_DOCK=1 HALCYON_START_PAGE=menuBar
reset_prefs; pref hideFromDock -bool true; pref showMenuBarIcon -bool false
shot "dock-and-icon-hidden-at-launch" "2 8" $MOCK $FRONT HALCYON_DEBUG_DOCK=1 HALCYON_START_PAGE=menuBar
{
  echo "== Dock checks:"
  grep -E "^(== dock|DOCK|!! dock)" "$LOG"
  if grep -q "NO WAY BACK IN" "$LOG"; then echo "!! FAILED: no Dock icon and no menu bar icon"; else echo "OK: always a Dock icon or a menu bar icon"; fi
  for report in "$HOME"/Library/Logs/DiagnosticReports/Halcyon*; do
    [[ -f "$report" ]] || continue
    echo "== crash report: $report"
    head -c 20000 "$report"
  done
} > "$OUT/dock.txt" 2>&1

# Settings carried over from MacFanControl, with no demo mode: the runner has no SMC, so the
# app falls back to demo data and shows two banners. Two banners made the window blank before
# (wrapped banner text set the page's minimum height). Starts hidden, then opens.
reset_prefs
defaults delete "$DOMAIN" migratedFromMacFanControl >/dev/null 2>&1 || true
defaults write "$LEGACY" showWindowAtLaunch -bool false
defaults write "$LEGACY" useFahrenheit -bool true
defaults write "$LEGACY" "NSWindow Frame main" "100 100 700 500 0 0 1024 768 "
defaults write "$LEGACY" "NSSplitView Subview Frames main, SidebarNavigationSplitView" -array "0,0,0,0,YES,NO" "0,0,700,500,NO,NO"
shot "migrated-settings" "2 8" HALCYON_DEBUG_REOPEN=1
{
  echo "== Halcyon preferences after the migration:"
  defaults read "$DOMAIN" 2>&1
} >> "$LOG"

# The PC session with a made-up PC (no network): full screen, then windowed with the
# customise panel open, then another palette with compact spacing (an older saved layout,
# with the mixer tile this version no longer has).
reset_prefs; pref showWindowAtLaunch -bool false
# "Foreground" in lsappinfo means Command-Tab lists Halcyon while the session is open.
CHECK="lsappinfo info -only ApplicationType Halcyon" \
  shot "pc-session" "9" $MOCK HALCYON_DEBUG_PC_SESSION=demo HALCYON_DEBUG_ICON_OUT="$OUT/pc-session-icon.png"
reset_prefs; pref showWindowAtLaunch -bool false
shot "pc-session-customise" "8" $MOCK HALCYON_DEBUG_PC_SESSION=demo-window-customize
reset_prefs; pref showWindowAtLaunch -bool false
pref pcSession.settings -data "$(printf '%s' '{"tiles":[{"kind":"cpu","size":"large","visible":true},{"kind":"gpu","size":"wide","visible":true},{"kind":"power","size":"small","visible":true},{"kind":"claude","size":"small","visible":true},{"kind":"mixer","size":"tall","visible":true},{"kind":"network","size":"wide","visible":true},{"kind":"temps","size":"small","visible":true},{"kind":"clock","size":"small","visible":true}],"palette":"aurora","backdrop":"gradient","density":"compact","every":2,"liveMeters":true,"graphSeconds":300,"fullScreen":true}' | xxd -p | tr -d '\n')"
shot "pc-session-aurora" "9" $MOCK HALCYON_DEBUG_PC_SESSION=demo

# Each device page of the PC session, reached the way a click reaches it.
for page in cpu gpu memory disk-0 network power sensors game processes system; do
  reset_prefs; pref showWindowAtLaunch -bool false
  shot "pc-page-$page" "9" $MOCK HALCYON_DEBUG_PC_SESSION=demo "HALCYON_DEBUG_PC_SESSION_PAGE=$page" \
    HALCYON_DEBUG_PC_SESSION_FOCUS=javaw.exe
done

# The PC link's windows, unpaired: the Remote PC window shows pairing, and the Mac mixer.
# Last, because macOS's local network prompt stays on screen after the app quits.
for scene in remote-pc mixer; do
  reset_prefs; pref showWindowAtLaunch -bool false
  shot "window-$scene" "6" $MOCK "HALCYON_DEBUG_OPEN_WINDOW=$scene"
done

ls -l "$OUT" >> "$LOG"
echo "Screenshots: $(ls "$OUT"/*.jpg 2>/dev/null | wc -l | tr -d ' ') in $OUT"
