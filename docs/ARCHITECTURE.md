# Architecture

Halcyon is a Swift Package (no Xcode project needed). Build with
`swift build -c release`; the scripts in `scripts/` assemble the `.app`.

## Targets

| Target | Kind | What it is |
|---|---|---|
| `FanControlCore` | library | Models (`Sensor`, `Fan`), the `FanService` protocol, SMC access via IOKit, helper client, `MockFanService`. |
| `FanControlEngine` | library | Curves, mixing, hysteresis, smoothing, profiles and their JSON store. Pure Swift, unit tested (see [UI.md](UI.md)). |
| `SystemMetrics` (+ `CSMART`) | library | Demand-driven monitors for CPU, GPU, memory, processes, disks and drive health (NVMe SMART through a small C shim). |
| `HUDKit` | library | The floating widget HUD: overlay window, the `HUDWidget` API, settings store, global shortcuts. |
| `Integrations` | library | Widgets for other apps: Claude Code, Dev Tasks, Downloads, Spotify, Discord (see [INTEGRATIONS.md](INTEGRATIONS.md)). |
| `HalcyonAudio` | library | The Mac's per-app volume mixer, through Core Audio process taps (macOS 14.2+). |
| `HalcyonLink` | library | The encrypted LAN link to Halcyon Link on a Windows PC (see [PC_LINK.md](PC_LINK.md)). |
| `Halcyon` | executable | The SwiftUI app: menu bar panel, main window, widgets, Keep Awake, PC windows. Talks to fans only through `FanService`. |
| `FanControlHelper` (product `halcyon-helper`) | executable | Runs as root under launchd and performs SMC **writes**. Doubles as a debug CLI. |

## The app

- **Menu bar panel** (`Panel/`): a strip of tabs (Fans, System, Disks, Keep Awake). Only the
  selected tab exists, and its monitors sample only while the panel is on screen.
- **Main window** (`Views/MainWindow.swift`): one searchable sidebar with every page, fan
  pages and settings alike, in groups (Fan Control, Monitoring, Tools, Essentials, Profiles
  and Safety, Halcyon).
- **Widget HUD** (`HUDKit`, `Overlay/`): click-through widgets over every app, shown with a
  global shortcut (⌥` by default).
- **Keep Awake** (`KeepAwake/`): an IOKit power assertion (like `caffeinate`), for a set
  time or until turned off, with its own shortcut. Nothing runs while it's off.
- **PC session** (`Link/Session/`): "Join session" opens the paired Windows PC's live
  dashboard in its own full-screen window (`PCSessionController`). Tiles, sizes, order,
  palette, backdrop and update rate are customisable and saved as one JSON value
  (`pcSession.settings`). It subscribes only to what its visible tiles show, at 1, 2 or 5
  second intervals. `LinkSession.startDemo()` fills it with a made-up PC for screenshots.
- **PC windows** (`Link/`, `Mixer/`): pairing, the Remote PC window (processes) and the PC session (`Link/Session`: overview tiles, device sidebar, device pages),
  and the Mac's own mixer. The PC's Claude Code usage reaches the Claude widget through
  `Link/ClaudeRemoteBridge.swift` (opt-in on the PC, see docs/PC_LINK.md).

Think of `FanService` like a Java interface: the UI is written against it, and
there are two implementations, the real one (`SMCFanService`) and a fake
(`MockFanService`) for previews and testing without hardware.

## Why a helper?

Reading temperatures and fan speeds from the SMC works as a normal user.
Changing fan speed needs root. An unsigned app cannot use Apple's blessed-helper
APIs (`SMJobBless` / `SMAppService` daemons need a Developer ID signature), so we
use a plain launchd daemon:

1. The app asks for the admin password once (standard macOS dialog) and runs an
   install script that copies the helper to
   `/Library/PrivilegedHelperTools/com.petrbytes.halcyon.helper` and its
   plist to `/Library/LaunchDaemons/com.petrbytes.halcyon.helper.plist`.
2. launchd starts the helper as root at boot.
3. The app connects to the helper over a Unix domain socket at
   `/var/run/com.petrbytes.halcyon.helper.sock` and sends one JSON object
   per line (see `HelperProtocol.swift`).

## Safety rules in the helper

- If no client has talked to it for 15 seconds (app quit, crashed or hung), every
  fan goes back to automatic.
- On SIGTERM / uninstall, every fan goes back to automatic.
- Targets are clamped to the fan's own min/max RPM from the SMC.
- If a trusted CPU/GPU sensor stays at 100 °C or above for three watchdog ticks
  (about 6 s), every fan goes to full speed and stays there until it is below 90 °C.
  Meanwhile only full-speed requests are accepted (and `setAllAuto`, so quitting still
  hands the fans back). Before v0.3.1 it put the fans on Auto and refused every write,
  which also blocked the app's own emergency "full speed".
- A sensor counts as trusted only while its last 30 readings hold at least 3 different
  values. Apple Silicon has `T` keys that are limits, not temperatures; some step once at
  boot and then hold (an M2 Pro's `Tf06`: 119 °C, then 98 °C after a restart).
- It periodically re-applies manual mode, because on M3+ macOS's `thermalmonitord`
  takes fans back and sleep/wake resets the unlock.
- Keep Awake with the lid closed (`setLidAwake`) turns system sleep off with
  `pmset -a disablesleep 1` for a 90 s lease that the app renews every 30 s. If the
  app stops renewing, on SIGTERM, and at the next start after a crash (a marker file in
  `/var/run` says Halcyon turned it off), the helper turns sleep back on.

## App bundle layout (produced by scripts/)

```
Halcyon.app/Contents/
  Info.plist                      (bundle id com.petrbytes.halcyon, LSUIElement = YES)
  MacOS/Halcyon             (app executable)
  Resources/halcyon-helper  (helper executable, copied at install time)
  Resources/com.petrbytes.halcyon.helper.plist (launchd plist template)
  Resources/install-helper.sh, Resources/uninstall-helper.sh
```
