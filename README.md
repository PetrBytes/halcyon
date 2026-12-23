<p align="center"><img src="Resources/AppIcon.png" width="128" alt="Halcyon icon: a kingfisher gliding on calm air"></p>

# Halcyon

A calm, lightweight control center for your Mac, free and open source. Fan curves work the
way [FanControl](https://getfancontrol.com/) does on Windows: pick a temperature sensor, draw
a curve, and let your fans follow it. Around that: live system monitoring in the menu bar,
floating widgets, Keep Awake, and a link to your Windows PC. No paid tier, no telemetry, and
nothing runs that you can't see.

> In Greek myth the halcyon, a kingfisher, could calm the wind and the sea.

> **Renamed:** Halcyon used to be called MacFanControl. MacFanControl 0.1.x can't update
> itself to Halcyon: download it below once. Your profiles and settings move over on first
> launch, and the old fan helper is replaced the first time you change a fan speed.

> **Status:** early development. Expect rough edges, and read the
> [safety notes](#safety) before you change fan speeds.

<p align="center">
  <img src="docs/screenshots/fans.jpg" width="500" alt="The Halcyon window on the Fans page">
  <img src="docs/screenshots/panel.jpg" width="205" alt="The menu bar panel: temperatures, fans and profile">
</p>
<p align="center">
  <img src="docs/screenshots/widgets.jpg" width="484" alt="Floating widgets over the desktop: a note, system, fans and top processes">
  <img src="docs/screenshots/keep-awake.jpg" width="221" alt="The Keep Awake tab of the menu bar panel">
</p>

<p align="center"><sub>Demo mode on a GitHub Actions Mac. More in <a href="docs/UI.md#screenshots-demo-mode">docs/UI.md</a>.</sub></p>

## Features

**Fans**

- Live fan speeds (RPM) and temperature sensors from the SMC
- Per-fan modes: **Auto** (macOS default), **Fixed**, and **Curve**
- Curve editor: temperature → fan speed points from any sensor, with mixing (max, average,
  min), hysteresis and smoothing. Click to add a point, drag to move, type exact values
- Profiles you can switch from the menu bar, export and import
- **Boost** (⇧⌘B): every fan to full speed until you stop it
- Safety: an emergency temperature sends every fan to full speed, alerts when a sensor passes
  a limit, and fans go back to automatic when Halcyon quits

**Menu bar**

- A panel with tabs: **Fans**, **System** (CPU and GPU load, per-core usage, busiest apps,
  memory pressure), **Disks** (space, live read and write, drive health, eject) and
  **Keep Awake**. Pick what each tab shows, or hide tabs
- The temperature (and optionally fan speed) next to the icon

**Widgets**

- Press ⌥\` for floating widgets over every app, even full-screen ones: System, Fans, Top
  Processes, sticky notes, Claude Code usage, Dev Tasks, Downloads, Spotify, Discord, and
  your Windows PC. Clicks pass straight through them
- Arrange them on screen, pick what each one shows, fade them when the pointer comes near

**Keep Awake**

- Keep the Mac from sleeping for 15 minutes to 8 hours, or until you turn it off, with or
  without the display on
- From the panel, a global shortcut, or automatically when Halcyon starts; turns itself off
  when the battery runs low. A sun in the menu bar shows it's on

**PC Link and sound**

- Pair a Windows PC running Halcyon Link and join a full-screen session of it: every core,
  temperature, fan, disk and network adapter, power draw, processes, and the frame rate and
  1% lows of the game you're playing, end-to-end encrypted on your own network
  ([details](docs/PC_LINK.md))
- **Mac Sound Mixer**: a volume for each app on this Mac (macOS 14.2+)

**Everything else**

- **Activity**: a task manager for apps and processes, with Quit and Force Quit
- One window for everything, with a searchable sidebar
- Themes (System, Ocean, Lavender, Rose, Sunset, Forest, Mint, Graphite, Midnight),
  Auto / Light / Dark, °C or °F
- Built-in updater (GitHub Releases)
- Light on CPU and memory: nothing is measured while you can't see it
- Universal app: runs natively on Apple Silicon and Intel Macs

### Keyboard shortcuts

| Keys | Does |
|---|---|
| ⌘1 ⌘2 ⌘3 | Fans, Curves and Sensors pages |
| ⌘, | Settings |
| ⇧⌘B | Boost on or off |
| ⌥\` | Show or hide the widgets (change it in Settings › Widgets) |
| ⌥⌘P, ⌥⌘M | Remote PC window, Mac Sound Mixer |
| your choice | Keep Awake on or off (Settings › Keep Awake) |

## Download and install

1. Go to the [Releases page](https://github.com/PetrBytes/halcyon/releases/latest)
   and download the `.dmg` (or the `.zip`).
2. Open the `.dmg` and drag the app into **Applications**.
3. Clear the download's quarantine flag once, in Terminal:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Halcyon.app
   ```

   The app is not signed with a paid Apple Developer ID, so without this step
   macOS blocks it on first launch. You only need to do it again after
   downloading a new version.
4. Open the app.

### Updates

The app checks GitHub Releases once a day (turn this off in **Settings › Updates**). When
a new version is out, a banner offers **Install and Relaunch**: the app downloads the
release `.zip`, checks it against the release's `SHA256SUMS.txt`, replaces itself and
restarts. Fans go back to automatic while it restarts. Old downloads and caches are
deleted automatically at every launch. (Update checks need the repository to be public.)

### If macOS still blocks it (Open Anyway)

**macOS 15 Sequoia and later**

1. Try to open the app once and dismiss the warning.
2. Open **System Settings → Privacy & Security**.
3. Scroll down to the message about the app being blocked and click **Open Anyway**.
4. Confirm with your password or Touch ID.

**macOS 14 Sonoma and earlier**: right-click (or Control-click) the app in
Finder, choose **Open**, then click **Open** in the dialog.

You can check a download against `SHA256SUMS.txt` from the release:

```sh
shasum -a 256 ~/Downloads/*.dmg
```

### Installing the fan helper

Reading sensors works for any user, but **writing** fan speeds to the SMC
needs root. The app ships a small helper (`halcyon-helper`) for that one job.
Because the app is not signed with a Developer ID, it cannot use Apple's
"blessed helper" system, so it installs a plain launchd daemon instead:

1. The first time you switch a fan off **Auto**, the app asks for your
   administrator password (the standard macOS dialog).
2. It copies the helper to `/Library/PrivilegedHelperTools/` and its launchd
   plist to `/Library/LaunchDaemons/`, and starts it. It runs as root and only
   accepts fan commands from the app over a local socket.
3. macOS may show a "background item added" notification. That is the helper; leave it enabled.

**Uninstalling:** set every fan back to **Auto**, use the app's uninstall
option (it runs `uninstall-helper.sh`, bundled inside the app at
`Halcyon.app/Contents/Resources/`), then delete the app. To do it by hand:

```sh
sudo launchctl bootout system/com.petrbytes.halcyon.helper
sudo rm -f /Library/LaunchDaemons/com.petrbytes.halcyon.helper.plist \
           /Library/PrivilegedHelperTools/com.petrbytes.halcyon.helper
```

## Safety

Changing fan speeds is low risk when done sensibly, but it is not risk free.

- **Setting fans too slow can overheat your Mac.** macOS will throttle the CPU
  and, in extreme cases, shut down to protect the hardware, but sustained high
  temperatures can shorten component life. Keep curves that reach full speed
  well before temperatures get high (for example 100% by 90–95 °C on Apple Silicon).
- **Never leave a fixed low speed running under heavy load** (games, video
  export, compiling).
- **The helper fails safe.** If the app quits, crashes or hangs for 15 seconds,
  or if the helper is stopped, every fan goes back to automatic control. If a
  CPU/GPU sensor stays above 100 °C, every fan runs at full speed until it cools. Fan targets are clamped to each fan's own min/max RPM.
- If you ever see fans stuck at an odd speed, reopen the app and set every fan
  to **Auto**, or restart the Mac.
- Fanless Macs (MacBook Air with Apple Silicon) have nothing to control; the
  app only shows temperatures there.
- This software is provided as is, under the MIT license, with **no warranty**.
  You use it at your own risk.

## Building from source

Requirements: macOS 14 Sonoma or newer to run; Xcode 15+ (Swift 5.9+) to build.
It's a Swift Package, so there is no Xcode project to open. [CLAUDE.md](CLAUDE.md) has the
working notes: how CI builds and screenshots every change, where things are, and pitfalls.

```sh
git clone https://github.com/PetrBytes/halcyon.git
cd halcyon
swift build                    # debug build
swift test                     # unit tests
./scripts/build-release.sh     # universal, ad-hoc signed Halcyon.app → dist/*.dmg, dist/*.zip
swift run Halcyon --mock       # try the app with simulated fans
```

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how the pieces fit together.

## Releases (for maintainers)

Every push and pull request is tested and built on GitHub Actions (`.github/workflows/build.yml`)
and the `.dmg`/`.zip` are attached to the run as artifacts.

To publish a release, push a version tag:

```sh
git tag v0.2.0
git push origin v0.2.0
```

The workflow builds the app and creates a GitHub Release with the `.dmg`,
`.zip`, and `SHA256SUMS.txt`. If `docs/releases/<tag>.md` exists, it opens the release
notes. Tags with a suffix (`v0.3.0-beta.1`) are marked as pre-releases.

## License

[MIT](LICENSE). The icon and logo are original artwork (`assets/brand/`). This is an
independent project and is not affiliated with Apple or with any other fan control or
system monitoring software.
