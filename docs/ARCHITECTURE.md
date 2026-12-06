# Architecture

MacFanControl is a Swift Package (no Xcode project needed). Build with
`swift build -c release`; the scripts in `scripts/` assemble the `.app`.

## Targets

| Target | Kind | What it is |
|---|---|---|
| `FanControlCore` | library | Models (`Sensor`, `Fan`), the `FanService` protocol, SMC access via IOKit, helper client, `MockFanService`. |
| `MacFanControl` | executable | The SwiftUI menu bar app: fan list, curve editor, profiles. Talks only to `FanService`. |
| `FanControlHelper` (product `macfancontrol-helper`) | executable | Runs as root under launchd and performs SMC **writes**. Doubles as a debug CLI. |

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
   `/Library/PrivilegedHelperTools/com.petrbytes.macfancontrol.helper` and its
   plist to `/Library/LaunchDaemons/com.petrbytes.macfancontrol.helper.plist`.
2. launchd starts the helper as root at boot.
3. The app connects to the helper over a Unix domain socket at
   `/var/run/com.petrbytes.macfancontrol.helper.sock` and sends one JSON object
   per line (see `HelperProtocol.swift`).

## Safety rules in the helper

- If no client has talked to it for 15 seconds (app quit, crashed or hung), every
  fan goes back to automatic.
- On SIGTERM / uninstall, every fan goes back to automatic.
- Targets are clamped to the fan's own min/max RPM from the SMC.
- If any CPU/GPU sensor goes above 100 °C, fans return to automatic so macOS's own
  thermal management takes over.
- It periodically re-applies manual mode, because on M3+ macOS's `thermalmonitord`
  takes fans back and sleep/wake resets the unlock.

## App bundle layout (produced by scripts/)

```
MacFanControl.app/Contents/
  Info.plist                      (bundle id com.petrbytes.macfancontrol, LSUIElement = YES)
  MacOS/MacFanControl             (app executable)
  Resources/macfancontrol-helper  (helper executable, copied at install time)
  Resources/com.petrbytes.macfancontrol.helper.plist (launchd plist template)
  Resources/install-helper.sh, Resources/uninstall-helper.sh
```
