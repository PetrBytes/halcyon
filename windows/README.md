# Halcyon Link for Windows

A small tray app for a Windows PC: a live view of the processor, graphics card, memory,
network and drives. Paired with Halcyon on a Mac, it lets the Mac show the same numbers,
and more (every temperature and fan, each disk and network adapter, the frame rate of the
game in front), over the local network. The Mac only watches; it can't change anything here.

It is one `.exe` of about 1 MB with nothing to install. It uses no CPU while it sits in the
tray, and samples only what a window or a connected Mac is looking at.

## Using it

- Run `HalcyonLink.exe`. Windows may warn that it is from an unknown publisher (the app is
  not code-signed): choose **More info**, then **Run anyway**.
- Click the tray icon to open the window; right-click it for the menu. **Settings** has
  "Start with Windows".
- **Settings › Games › Frame rate counter › Allow** lets the Mac show the frame rate, 1% and
  0.1% lows and session time of the game in front. Windows asks for administrator approval
  once, to add you to the Performance Log Users group; sign out and back in afterwards.
  Frames are only counted while a Mac is showing them.
- For every temperature and fan on the board, run HWiNFO with "Shared Memory Support" on.
  Halcyon Link reads it when it is there and needs nothing else.
- To let a Mac connect: **Link › Pair a Mac**, then on the Mac open Halcyon's **PC Link**
  page, click **Pair a PC** and choose this PC. The Mac shows a 12-digit code; type it
  into the PC. Windows asks once to allow the app through the firewall on private networks.
- **Link** lists the paired Macs. Removing one ends its session at once.

## Security in short

The full design, and the threat it assumes, is in [docs/PC_LINK.md](../docs/PC_LINK.md).

- Local network only: replies have a hop limit of 1, peers outside the PC's own subnet are
  dropped before a byte is read, and the app never asks a router to open a port.
- Nothing listens until a Mac is paired or "Pair a Mac" is open.
- Every session is encrypted (P-256 key agreement with fresh keys, AES-256-GCM) and only
  starts for a Mac whose key was saved at pairing. Pairing needs the code typed at the PC.
- A paired Mac can only read stats. There is no command at all: nothing for settings, files,
  programs, input or anything else.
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
| The real app on a real desktop: a script clicks through the pages and pairs by typing the code (written for the old mixer; needs updating) | `tools/app_check.py` (not run in CI) |
| Crashes and leaks: random clicks, drags, scrolling and typing all over the window for as long as asked (`--dry-run`) | `tools/app_monkey.py --seconds 300` (not run in CI) |
| What the samplers see on this PC | `build/probe.exe` |

## Switches for testing

| Switch | Effect |
| --- | --- |
| `--tray` | start in the tray without opening the window (what "Start with Windows" uses) |
| `--page system\|link\|settings` | the page the window opens on |
| `--pair` | open "Pair a Mac" at start |
| `--quit` | ask the running copy to exit |
| `--data-dir <folder>` | keep the key, the paired Macs and the settings somewhere else |
| `--loopback` | listen on 127.0.0.1 only and don't advertise (no firewall prompt) |
| `--port <n>` | listen on another port |
| `--solid` | no Mica or acrylic behind the windows |
| `--shots <folder>` | save a picture of every page, then exit |
| `--bench` | draw as fast as the display allows for four seconds and write the frame rate to `bench.txt` in the data folder |
| `--ui-map` | keep `ui-main.txt` in the data folder: where every control is, for `tools/app_check.py` |
| `--dry-run` | every control still moves, but "Start with Windows" isn't changed |

## Layout

| Path | What |
| --- | --- |
| `src/core` | The protocol with no I/O: frames, JSON, pairing, session keys, the connection state machine, abuse limits. Portable C++20 |
| `src/win` | Windows: CNG crypto, the DPAPI key store, the network server, stats (PDH, NVML, DXGI, SMBIOS), sensors (HWiNFO shared memory) and the game frame counter (ETW) |
| `src/ui` | Drawing (Direct2D and DirectWrite through DirectComposition), a small immediate-mode toolkit, and the pages |
| `src/app` | `hub.cpp` ties the pieces together; `main.cpp` is the tray icon and the windows |
