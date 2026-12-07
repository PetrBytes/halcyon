# Halcyon

A calm, lightweight control center for your Mac's fans and system, free and open source.
Fan curves work the way [FanControl](https://getfancontrol.com/) does on Windows: pick a
temperature sensor, draw a curve, and let your fans follow it. Live system monitoring lives
in the menu bar. No paid tier, no telemetry.

> In Greek myth the halcyon was a bird that could calm the wind and the sea.

> **Renamed:** Halcyon used to be called MacFanControl. Your profiles and settings move
> over on first launch, and the old fan helper is replaced the first time you install the new one.

> **Status:** early development. Expect rough edges, and read the
> [safety notes](#safety) before you change fan speeds.

## Features

- Live readout of fan speeds (RPM) and temperature sensors from the SMC
- Per-fan modes: **Auto** (macOS default), **Fixed RPM**, and **Custom curve**
- Curve editor: temperature → fan speed points, using any sensor as the source.
  Click to add a point, drag to move it, type exact values, right-click to delete
- Sensors grouped into readable packages (performance cores, GPU, SSD, battery...) with
  average and hottest values; keys that aren't real temperatures are hidden
- Built-in updater (GitHub Releases), light on CPU and memory when the window is closed
- Menu bar readout
- **Boost** button (⇧⌘B): every fan to full speed until you stop it
- Temperature alerts: a notification when any sensor passes a limit you choose
- Themes (System, Ocean, Lavender, Rose, Sunset, Forest, Mint, Graphite, Midnight),
  Auto / Light / Dark appearance, °C or °F
- Keyboard shortcuts: ⌘1–⌘4 switch pages, ⌘, opens Settings
- Restores Apple's automatic control when you quit the app or switch a fan back to Auto
- Universal app: runs natively on Apple Silicon and Intel Macs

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
  if the helper is stopped, or if a CPU/GPU sensor passes 100 °C, every fan goes
  back to automatic control. Fan targets are clamped to each fan's own min/max RPM.
- If you ever see fans stuck at an odd speed, reopen the app and set every fan
  to **Auto**, or restart the Mac.
- Fanless Macs (MacBook Air with Apple Silicon) have nothing to control; the
  app only shows temperatures there.
- This software is provided as is, under the MIT license, with **no warranty**.
  You use it at your own risk.

## Building from source

Requirements: macOS 14 Sonoma or newer to run; Xcode 15+ (Swift 5.9+) to build.
It's a Swift Package, so there is no Xcode project to open.

```sh
git clone https://github.com/PetrBytes/halcyon.git
cd halcyon
swift build                    # debug build
swift test                     # unit tests
./scripts/build-release.sh     # universal, ad-hoc signed Halcyon.app → dist/*.dmg, dist/*.zip
```

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how the pieces fit together.

## Releases (for maintainers)

Every push and pull request is tested and built on GitHub Actions (`.github/workflows/build.yml`)
and the `.dmg`/`.zip` are attached to the run as artifacts.

To publish a release, push a version tag:

```sh
git tag v0.1.0
git push origin v0.1.0
```

The workflow builds the app and creates a GitHub Release with the `.dmg`,
`.zip`, and `SHA256SUMS.txt`. Tags with a suffix (`v0.2.0-beta.1`) are marked
as pre-releases.

## License

[MIT](LICENSE). This is an independent project and is not affiliated with Apple
or with any other fan control software.
