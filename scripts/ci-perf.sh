#!/usr/bin/env bash
# What the widget HUD and the menu bar panel cost, measured on CI for commits whose message
# contains [perf]. Results land in ./perf, which the workflow publishes in
# ci-results/<branch>/perf/.
#
# Launches build/Halcyon.app in demo mode with HALCYON_DEBUG_PERF=1, which plays a fixed
# timeline (PerfScenario in Sources/Halcyon/DebugHooks.swift): idle, HUD shown, HUD toggled
# every 0.1 s, idle, menu bar panel opened and closed every 0.3 s, idle. The first run records
# the CPU time Halcyon, Control Center and the WindowServer use in each phase (cpu.txt). The
# second run records a `sample` call graph of Halcyon in each busy phase (sample-*.txt).
set -uo pipefail

cd "$(dirname "$0")/.."
EXE="$PWD/build/Halcyon.app/Contents/MacOS/Halcyon"
OUT="$PWD/perf"
DOMAIN="com.petrbytes.halcyon"

[[ -x "$EXE" ]] || { echo "error: $EXE not found; run scripts/build-release.sh first" >&2; exit 1; }
rm -rf "$OUT" && mkdir -p "$OUT"

reset_prefs() {
  defaults delete "$DOMAIN" >/dev/null 2>&1 || true
  defaults write "$DOMAIN" migratedFromMacFanControl -bool true
  defaults write "$DOMAIN" checkForUpdatesAutomatically -bool false
  defaults write "$DOMAIN" showWindowAtLaunch -bool false
}

now() { perl -MTime::HiRes=time -e 'printf "%.2f", time'; }

# CPU seconds a process has used so far ("ps -o time" prints [[hh:]mm:]ss.cc).
cpu_seconds() {
  local t
  t=$(ps -o time= -p "$1" 2>/dev/null | tr -d ' ')
  [[ -z "$t" ]] && { echo 0; return; }
  awk -v t="$t" 'BEGIN { n = split(t, p, ":"); s = 0; for (i = 1; i <= n; i++) s = s * 60 + p[i]; printf "%.2f", s }'
}
rss_mb() { ps -o rss= -p "$1" 2>/dev/null | awk '{ printf "%.0f", $1 / 1024 }'; }

launch() {
  reset_prefs
  HALCYON_MOCK=1 HALCYON_DEBUG_PERF=1 "$EXE" >"$OUT/app-$1.log" 2>&1 &
  APP_PID=$!
  START=$(now)
}

# Sleeps until SECONDS after launch.
at() {
  local left
  left=$(awk -v s="$START" -v n="$(now)" -v t="$1" 'BEGIN { d = s + t - n; if (d > 0) printf "%.2f", d; else print 0 }')
  sleep "$left"
}

stop_app() {
  kill "$APP_PID" 2>/dev/null
  sleep 1
  kill -9 "$APP_PID" 2>/dev/null
  wait "$APP_PID" 2>/dev/null
}

CC_PID=$(pgrep -x ControlCenter | head -n 1)
WS_PID=$(pgrep -x WindowServer | head -n 1)
echo "ControlCenter pid ${CC_PID:-none}, WindowServer pid ${WS_PID:-none}" > "$OUT/processes.txt"

# --- Run 1: CPU per phase -----------------------------------------------------------------
NAMES=("idle" "hud shown" "hud toggled every 0.1 s" "idle after hud" "panel opened and closed every 0.3 s" "idle after panel")
STARTS=(4 11 20 32 40 52)
ENDS=(10 20 30 40 50 60)

launch cpu
{
  printf "%-38s %7s %9s %14s %14s %11s\n" "phase" "seconds" "Halcyon%" "ControlCenter%" "WindowServer%" "Halcyon MB"
  for i in "${!NAMES[@]}"; do
    at "${STARTS[$i]}"
    t0=$(now); h0=$(cpu_seconds "$APP_PID")
    c0=$([[ -n "$CC_PID" ]] && cpu_seconds "$CC_PID" || echo 0)
    w0=$([[ -n "$WS_PID" ]] && cpu_seconds "$WS_PID" || echo 0)
    at "${ENDS[$i]}"
    t1=$(now); h1=$(cpu_seconds "$APP_PID")
    c1=$([[ -n "$CC_PID" ]] && cpu_seconds "$CC_PID" || echo 0)
    w1=$([[ -n "$WS_PID" ]] && cpu_seconds "$WS_PID" || echo 0)
    awk -v name="${NAMES[$i]}" -v t0="$t0" -v t1="$t1" -v h0="$h0" -v h1="$h1" -v c0="$c0" -v c1="$c1" \
        -v w0="$w0" -v w1="$w1" -v mb="$(rss_mb "$APP_PID")" 'BEGIN {
      d = t1 - t0; if (d <= 0) d = 1
      printf "%-38s %7.1f %9.1f %14.1f %14.1f %11s\n", name, d, 100 * (h1 - h0) / d, 100 * (c1 - c0) / d, 100 * (w1 - w0) / d, mb
    }'
    if [[ $i -eq 2 ]]; then
      top -l 1 -o cpu -n 12 -stats pid,command,cpu,mem > "$OUT/top-during-hud-toggling.txt" 2>&1
    fi
  done
} > "$OUT/cpu.txt" 2>&1
stop_app
cat "$OUT/cpu.txt"

# --- Run 2: where the time goes ---------------------------------------------------------
launch sample
at 12; sample "$APP_PID" 6 -mayDie -file "$OUT/sample-hud-shown.txt" >/dev/null 2>&1
at 21; sample "$APP_PID" 7 -mayDie -file "$OUT/sample-hud-toggling.txt" >/dev/null 2>&1
at 32; sample "$APP_PID" 6 -mayDie -file "$OUT/sample-idle-after-hud.txt" >/dev/null 2>&1
at 41; sample "$APP_PID" 7 -mayDie -file "$OUT/sample-panel-toggling.txt" >/dev/null 2>&1
at 60
stop_app
ls -la "$OUT"
