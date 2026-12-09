#!/usr/bin/env bash
# Builds Halcyon Link for Windows with MSYS2's UCRT64 g++ (the same compiler locally and in CI).
#
#   ./build.sh            the app (build/HalcyonLink.exe) and the tests
#   ./build.sh test       build, then run the unit tests, the fuzz tests and the end-to-end test
#   VERSION=0.2.1 ./build.sh
#
# The end-to-end test (tools/mac_sim.py) plays the Mac in Python and needs the `cryptography`
# package; it is skipped when no Python has it, unless REQUIRE_E2E=1.
#
# It runs at low priority on half the cores, so the PC stays usable while it builds.
set -euo pipefail
cd "$(dirname "$0")"

# Run from Git Bash on a PC with MSYS2 in the usual place, put its compiler first: Git Bash
# ships older copies of the same DLLs and g++ fails silently when it finds those. An MSYS2
# UCRT64 shell (CI) already has the right one.
if [ "${MSYSTEM:-}" != "UCRT64" ] && [ -d /c/msys64/ucrt64/bin ]; then export PATH=/c/msys64/ucrt64/bin:$PATH; fi

VERSION=${VERSION:-0.0.0}
NUMBERS=$(echo "$VERSION" | sed -E 's/^v//; s/[^0-9.].*$//' | awk -F. '{printf "%d,%d,%d,0", $1, $2, $3}')
JOBS=${JOBS:-$(( ($(nproc) + 1) / 2 ))}
NICE=""
if command -v nice >/dev/null 2>&1; then NICE="nice -n 15"; fi

OUT=build
OBJ=$OUT/obj
mkdir -p "$OBJ"

COMMON="-std=c++20 -O2 -g0 -Wall -Wextra -Wpedantic -Wshadow -Wconversion -Wno-sign-conversion
  -D_GLIBCXX_ASSERTIONS -DUNICODE -D_UNICODE -DWIN32_LEAN_AND_MEAN -DNOMINMAX -D_WIN32_WINNT=0x0A00
  -ffunction-sections -fdata-sections -fstack-protector-strong -DHL_VERSION=\"$VERSION\""
LINK="-static -Wl,--gc-sections,--dynamicbase,--nxcompat,--high-entropy-va -s"

CORE="src/core/bytes.cpp src/core/json.cpp src/core/frame.cpp src/core/crypto_util.cpp src/core/proto.cpp
  src/core/peer.cpp src/core/claude.cpp src/core/power.cpp src/win/crypto_cng.cpp"
WIN="src/win/util.cpp src/win/keystore.cpp src/win/server.cpp src/win/stats.cpp src/win/sensors.cpp src/win/game.cpp
  src/win/claude.cpp src/app/hub.cpp"
UI="src/ui/canvas.cpp src/ui/ui.cpp src/ui/pages.cpp src/app/main.cpp"
TESTS="tests/core_tests.cpp tests/claude_tests.cpp tests/power_tests.cpp tests/probe.cpp tests/link_host.cpp tests/fuzz.cpp"

object() { echo "$OBJ/$(echo "$1" | tr '/' '_' | sed 's/\.cpp$/.o/')"; }
objects() { for f in "$@"; do object "$f"; done; }

compile_one() {
    local source=$1 target
    target=$(object "$source")
    # Rebuild when the source or any header is newer than the object.
    if [ -f "$target" ] && [ -z "$(find src tests build.sh -newer "$target" \( -name '*.h' -o -name 'build.sh' \) -print -quit)" ] \
        && [ ! "$source" -nt "$target" ]; then
        return 0
    fi
    echo "  compile $source"
    $NICE g++ $COMMON -c "$source" -o "$target"
}
export -f compile_one object
export OBJ COMMON NICE

SOURCES="$CORE $WIN $UI"
for t in $TESTS; do [ -f "$t" ] && SOURCES="$SOURCES $t"; done
echo "Building Halcyon Link $VERSION with $JOBS jobs"
printf '%s\n' $SOURCES | xargs -P "$JOBS" -I{} bash -c 'compile_one "$@"' _ {}

# The resource compiler reads the version from a generated header: quoting a string through
# windres is different in every shell.
printf '#define HL_VERSION "%s"
#define HL_VERSION_NUMBERS %s
' "$VERSION" "$NUMBERS" > "$OBJ/version.h"
$NICE windres --codepage=65001 -I res -I "$OBJ" res/app.rc -O coff -o "$OBJ/app.res.o"

SYSTEM="-lbcrypt -lcrypt32 -lws2_32 -liphlpapi -ldnsapi -lwinhttp -lpdh -lntdll -lversion -ldxgi -lpowrprof"
COM="-lole32 -loleaut32 -luuid -lshell32"
GRAPHICS="-ld2d1 -ld3d11 -ldxgi -ldcomp -ldwrite -lwindowscodecs -ldwmapi -lgdi32 -luser32 -ladvapi32"

echo "  link HalcyonLink.exe"
$NICE g++ -municode -mwindows -o "$OUT/HalcyonLink.exe" $(objects $CORE $WIN $UI) "$OBJ/app.res.o" $LINK $SYSTEM $COM $GRAPHICS
echo "  link tests"
$NICE g++ -o "$OUT/core_tests.exe" $(objects $CORE tests/core_tests.cpp tests/claude_tests.cpp tests/power_tests.cpp) $LINK -lbcrypt
$NICE g++ -o "$OUT/probe.exe" $(objects $CORE $WIN tests/probe.cpp) $LINK $SYSTEM $COM
$NICE g++ -o "$OUT/link_host.exe" $(objects $CORE $WIN tests/link_host.cpp) $LINK $SYSTEM $COM
$NICE g++ -o "$OUT/fuzz.exe" $(objects $CORE tests/fuzz.cpp) $LINK -lbcrypt
ls -l "$OUT"/*.exe | awk '{printf "  %8.0f KiB  %s\n", $5 / 1024, $9}'

if [ "${1:-}" = "test" ]; then
    echo "Unit tests"
    "$OUT/core_tests.exe" | { grep -v '^ok ' || true; }
    echo "Fuzz tests"
    "$OUT/fuzz.exe" 200000
    echo "End-to-end test"
    PYTHON=""
    for candidate in "py -3" python3 python; do
        if $candidate -c "import cryptography" >/dev/null 2>&1; then
            PYTHON=$candidate
            break
        fi
    done
    if [ -n "$PYTHON" ]; then
        $PYTHON tools/mac_sim.py --host "$OUT/link_host.exe" | { grep -v '^ok ' || true; }
    elif [ "${REQUIRE_E2E:-}" = "1" ]; then
        echo "  no Python with the cryptography package was found" >&2
        exit 1
    else
        echo "  skipped: no Python with the cryptography package was found"
    fi
fi
