# Halcyon Link for Windows

A small tray app for a Windows PC. On its own it is a volume mixer (every output, every app,
and SteelSeries Sonar's channels when Sonar is running) and a live view of the processor,
graphics card, memory, network and drives. Paired with Halcyon on a Mac, it lets the Mac
show the same numbers and move the same sliders over the local network.

It is one `.exe` of about 1 MB with nothing to install. It uses no CPU while it sits in the
tray, and samples only what a window or a connected Mac is looking at.

## Using it

- Run `HalcyonLink.exe`. Windows may warn that it is from an unknown publisher (the app is
  not code-signed): choose **More info**, then **Run anyway**.
- Click the tray icon for the mixer; right-click it for the menu. **Settings** has
  "Start with Windows".
- In the tray mixer, **Switch output** changes which speakers or headphones Windows plays
  through. Scrolling over a row changes its volume two percent at a time, a double-click
  on a slider puts it back to 100%, and a middle click on the tray icon mutes or unmutes
  the sound. **Settings** can also give the tray mixer a shortcut that works from any app
  or game. It starts as Ctrl + Alt + M; click the keys next to the switch and press new ones
  to change it (Esc cancels), for when another program already uses that combination.
- To let a Mac connect: **Link › Pair a Mac**, then on the Mac open Halcyon's **PC Link**
  page, click **Pair a PC** and choose this PC. The Mac shows a 12-digit code; type it
  into the PC. Windows asks once to allow the app through the firewall on private networks.
- **Link** lists the paired Macs. Removing one ends its session at once.

The PC's own mixer is always the source of truth: a change made on the Mac is applied here
and the Mac then shows what Windows actually has.

## Security in short

The full design, and the threat it assumes, is in [docs/PC_LINK.md](../docs/PC_LINK.md).

- Local network only: replies have a hop limit of 1, peers outside the PC's own subnet are
  dropped before a byte is read, and the app never asks a router to open a port.
- Nothing listens until a Mac is paired or "Pair a Mac" is open.
- Every session is encrypted (P-256 key agreement with fresh keys, AES-256-GCM) and only
  starts for a Mac whose key was saved at pairing. Pairing needs the code typed at the PC.
- A paired Mac can read stats and change volumes, mutes and the default output. There is no
  command for files, programs, input or anything else.
- The PC's key and the list of Macs are kept in a file encrypted with DPAPI for the
  signed-in Windows user.
- Connection attempts and failures are rate-limited per address.

## Building

MSYS2 with the UCRT64 toolchain (`pacman -S mingw-w64-ucrt-x86_64-gcc`), then from Git Bash
or an MSYS2 UCRT64 shell:

```sh
./build.sh                 # build/HalcyonLink.exe and the test programs
./build.sh test            # also runs the unit tests, the fuzz tests and the end-to-end test
VERSION=0.2.1 ./build.sh
```

CI does the same on every push that touches `windows/` (`.github/workflows/windows.yml`),
keeps the `.exe` as an artifact, and writes the outcome to the branch
`ci-results/<branch>-windows`. On a version tag the `.exe` is added to the GitHub Release.

## Tests

| What | Where |
| --- | --- |
| Unit tests of the protocol, with the vectors shared with the Mac app | `tests/core_tests.cpp` |
| Fuzzing of the frame decoder, the JSON reader, the parsers and the connection state machine | `tests/fuzz.cpp` (`build/fuzz.exe [rounds] [seed]`) |
| End to end over TCP: a Python "Mac" pairs with the real server and key store, then tries what a paired Mac may do and what nobody may | `tools/mac_sim.py` with `tests/link_host.cpp` (needs Python's `cryptography` package) |
| The real app on a real desktop: a script clicks through the pages, pairs by typing the code, checks what a Mac receives, moves a slider by dragging and with the wheel, and tries the tray icon and the tray mixer | `tools/app_check.py` (not run in CI) |
| Crashes and leaks: random clicks, drags, scrolling and typing all over both windows for as long as asked, with the PC's sound left untouched (`--dry-run`) | `tools/app_monkey.py --seconds 300` (not run in CI) |
| What the samplers see on this PC | `build/probe.exe` |

## Switches for testing

| Switch | Effect |
| --- | --- |
| `--tray` | start in the tray without opening the window (what "Start with Windows" uses) |
| `--flyout` | start with the tray mixer open |
| `--page mixer\|system\|link\|settings` | the page the window opens on |
| `--pair` | open "Pair a Mac" at start |
| `--quit` | ask the running copy to exit |
| `--data-dir <folder>` | keep the key, the paired Macs and the settings somewhere else |
| `--loopback` | listen on 127.0.0.1 only and don't advertise (no firewall prompt) |
| `--port <n>` | listen on another port |
| `--solid` | no Mica or acrylic behind the windows |
| `--shots <folder>` | save a picture of every page, then exit |
| `--bench` | draw as fast as the display allows for four seconds and write the frame rate to `bench.txt` in the data folder |
| `--ui-map` | keep `ui-main.txt` and `ui-flyout.txt` in the data folder: where every control is, for `tools/app_check.py` |
| `--dry-run` | every control still moves, but no volume, mute, default output or "Start with Windows" is changed, by the windows or by a Mac |

## Layout

| Path | What |
| --- | --- |
| `src/core` | The protocol with no I/O: frames, JSON, pairing, session keys, the connection state machine, abuse limits. Portable C++20 |
| `src/win` | Windows: CNG crypto, the DPAPI key store, the network server, stats (PDH, NVML, DXGI), the mixer (WASAPI) and Sonar |
| `src/ui` | Drawing (Direct2D and DirectWrite through DirectComposition), a small immediate-mode toolkit, and the pages |
| `src/app` | `hub.cpp` ties the pieces together; `main.cpp` is the tray icon and the windows |
