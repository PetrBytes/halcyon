#!/usr/bin/env bash
# What the widget HUD and the menu bar panel cost, measured on CI for commits whose message
# contains [perf]. Results land in ./perf, which the workflow publishes in
# ci-results/<branch>/perf/.
#
# Launches build/Halcyon.app in demo mode with HALCYON_DEBUG_PERF=1, which plays a fixed
# timeline (PerfScenario in Sources/Halcyon/DebugHooks.swift): idle, HUD shown, HUD toggled
# every 0.25 s, idle, menu bar panel opened and closed every 0.3 s, idle, the main window in
# front with its stars twinkling, then still, and idle once more. The first run records
# the CPU time Halcyon, Control Center and the WindowServer use in each phase (cpu.txt), and
# the app logs what is on screen at the end of each (app-cpu.log). Then each phase is played
# again in a launch of its own for a `sample` call graph (sample-*.txt), with Halcyon's own
# frames named from the unstripped copy of the same binary (build/Halcyon.unstripped).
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

launch() {   # launch LOG-NAME [PHASE]
  reset_prefs
  HALCYON_MOCK=1 HALCYON_DEBUG_PERF=1 HALCYON_DEBUG_PERF_PHASE="${2:-}" "$EXE" >"$OUT/app-$1.log" 2>&1 &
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
NAMES=("idle" "hud shown" "hud toggled every 0.25 s" "idle after hud" "panel opened and closed every 0.3 s" "idle after panel"
       "main window, stars twinkling" "main window, stars still" "idle after window")
STARTS=(4 11 20 32 40 52 62 72 82)
ENDS=(10 20 30 40 50 60 70 80 90)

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
# One launch per phase (PerfScenario.single), sampled 6 s from its start time. `sample` takes
# a while to name frames after it stops; with a launch of its own, no phase runs late.
PHASES=("idle 4" "hud-shown 4" "hud-toggling 4" "idle-after-hud 7" "panel-toggling 4" "idle-after-panel 7"
        "window 4" "window-still 4")
for entry in "${PHASES[@]}"; do
  read -r name start <<<"$entry"
  launch "sample-$name" "$name"
  at "$start"
  sample "$APP_PID" 6 -mayDie -file "$OUT/sample-$name.txt" >/dev/null 2>&1
  stop_app
done

# The app's binary is stripped; the copy kept before stripping has the same code with names.
UNSTRIPPED="$PWD/build/Halcyon.unstripped"
[[ -f "$UNSTRIPPED" ]] || UNSTRIPPED=""
symbolize() {
  local file=$1 load
  [[ -f "$file" && -n "$UNSTRIPPED" ]] || return 0
  load=$(grep -m 1 -oE '\(in Halcyon\)  load address 0x[0-9a-f]+' "$file" | awk '{ print $NF }')
  [[ -n "$load" ]] || return 0
  grep -oE '\(in Halcyon\)  load address 0x[0-9a-f]+ \+ 0x[0-9a-f]+  \[0x[0-9a-f]+\]' "$file" \
    | grep -oE '0x[0-9a-f]+\]$' | tr -d ']' | sort -u > "$file.addrs"
  [[ -s "$file.addrs" ]] || { rm -f "$file.addrs"; return 0; }
  # One atos call per 200 addresses; it prints one line per address, in order.
  xargs -n 200 atos -arch arm64 -o "$UNSTRIPPED" -l "$load" < "$file.addrs" > "$file.syms" 2>/dev/null
  # Names only if atos gave one line per address; a shifted list would name the wrong frames.
  [[ $(wc -l < "$file.syms") -eq $(wc -l < "$file.addrs") ]] || { rm -f "$file.addrs" "$file.syms"; return 0; }
  paste -d '\t' "$file.addrs" "$file.syms" > "$file.map"
  awk -F '\t' 'NR == FNR { map[$1] = $2; next }
    {
      if (match($0, /\?\?\?  \(in Halcyon\)  load address 0x[0-9a-f]+ \+ 0x[0-9a-f]+  \[0x[0-9a-f]+\]/)) {
        seg = substr($0, RSTART, RLENGTH); addr = seg; sub(/.*\[/, "", addr); sub(/\]$/, "", addr)
        if (addr in map && map[addr] != "") $0 = substr($0, 1, RSTART - 1) map[addr] "  [" addr "]" substr($0, RSTART + RLENGTH)
      }
      print
    }' "$file.map" "$file" > "$file.tmp" && mv "$file.tmp" "$file"
  rm -f "$file.addrs" "$file.syms" "$file.map"
}
echo "unstripped binary: ${UNSTRIPPED:-not found}" >> "$OUT/processes.txt"
for f in "$OUT"/sample-*.txt; do symbolize "$f"; done
ls -la "$OUT"
