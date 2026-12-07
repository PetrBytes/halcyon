#!/usr/bin/env bash
# Opens build/Halcyon.app a few times and records what it shows, in ./ui-snapshot/<run>/:
# a screenshot (screen.jpg), the app's own dump of its windows (views.txt, accessibility.txt,
# window-N.png; see Sources/Halcyon/UIDump.swift) and its output. Then the app's log, a sample
# and its saved preferences. CI runs this when the commit message contains "[ui]" and publishes
# the folder with the ci-results/<branch> summary, so the UI can be checked without a Mac.
#
# Runs:
#   real-fans         the real fan service, as on a Mac without the helper (the runner has no fans)
#   mock-fans         simulated fans (HALCYON_MOCK=1)
#   mock-activity     the Activity page (process list)
#   mock-widgets-hud  the Widgets page with the widget HUD shown at launch
# The HUD is shown through a launch argument (NSArgumentDomain), which isn't saved.
set -uo pipefail
cd "$(dirname "$0")/.."
OUT="$PWD/ui-snapshot"
BIN="$PWD/build/Halcyon.app/Contents/MacOS/Halcyon"
rm -rf "$OUT" && mkdir -p "$OUT"
[ -x "$BIN" ] || { echo "no app at $BIN (run scripts/build-release.sh first)" | tee "$OUT/notes.txt"; exit 1; }

# screencapture waits for a Screen Recording prompt if the runner lacks the permission, and
# nobody can answer it there: give up after 15 s.
snap() {
  screencapture -x -t jpg "$1" 2>>"$OUT/notes.txt" &
  local pid=$! i
  for i in $(seq 1 30); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.5
  done
  kill "$pid" 2>/dev/null
  echo "$1: screencapture timed out (no Screen Recording permission?)" >> "$OUT/notes.txt"
}

# run <name> <start page> <mock: 0 or 1> [launch arguments...]
run() {
  local name=$1 page=$2 mock=$3
  shift 3
  local dir="$OUT/$name"
  mkdir -p "$dir"
  local vars=(HALCYON_START_PAGE="$page" HALCYON_UI_DUMP="$dir" HALCYON_UI_DUMP_DELAY=5)
  [ "$mock" = 1 ] && vars+=(HALCYON_MOCK=1)
  env "${vars[@]}" "$BIN" "$@" >"$dir/output.txt" 2>&1 &
  local pid=$!
  sleep 8
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "$name: the app quit or crashed before the screenshot" >> "$OUT/notes.txt"
    return
  fi
  snap "$dir/screen.jpg"
  if [ "$name" = real-fans ]; then sample "$pid" 2 -file "$dir/sample.txt" >/dev/null 2>&1; fi
  kill "$pid"
  wait "$pid" 2>/dev/null
  sleep 1
}

# {"showAtLaunch":true} as property-list data, for -hud.settings.
HUD_AT_LAUNCH="<$(printf '%s' '{"showAtLaunch":true}' | xxd -p | tr -d '\n')>"

run real-fans fans 0
run mock-fans fans 1
run mock-activity activity 1
run mock-widgets-hud widgets 1 -hud.settings "$HUD_AT_LAUNCH"
defaults read com.petrbytes.halcyon > "$OUT/defaults.txt" 2>&1
log show --last 5m --style compact --predicate 'process == "Halcyon"' > "$OUT/log.txt" 2>&1
ls -lR "$OUT"
