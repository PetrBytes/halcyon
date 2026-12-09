# Working on Halcyon

Halcyon is a macOS menu bar app (Swift Package, SwiftUI, macOS 14+): fan control with curves,
live system monitoring, a floating widget HUD, Keep Awake, and a link to a Windows PC. This
file is for whoever works on it next, human or AI. Read it before changing anything.

## Ground rules

- **Never copy other apps.** Vorssaint and Macs Fan Control were references for features and
  layout only. Don't copy their code, icons, images, strings or names.
- **Stay light.** Nothing samples while nobody is looking: monitors run only while a view that
  shows them is on screen (`.task { await X.shared.demand() }`, and in the menu bar panel
  `.sampling(_:)`, which follows `PanelPresence`). New features must cost nothing while off.
  Live numbers refresh on one shared heartbeat, every 2 s by default (`LivePace`, Settings ›
  General); count a monitor's interval in heartbeats, and publish only changes the eye can see.
- **Fail safe with fans.** Every path that can't control a fan hands it back to macOS (Auto).
  The helper does the same on its own (see docs/ARCHITECTURE.md).
- **Keep the look.** The default Halcyon theme is the brand (docs/UI.md, "The look"): orange
  only for a page's main action, wing blue for the rest. Every colour comes from `Palette` (HUDKit,
  Display P3) or the theme (`@Environment(\.appTheme)`), every card from `CardSurface`, every
  segmented choice from `PillPicker`: no `.green`, `.purple` or system segmented controls in
  views, or one theme stops matching the rest. Anything that moves must be cheap,
  stop when its window isn't in front, and respect Reduce Motion.
- Plain, short UI text in sentence case. No telemetry.

## Building and testing

- On a Mac: `swift build`, `swift test`, `swift run Halcyon --mock` (demo fans), and
  `./scripts/build-release.sh` for `build/Halcyon.app` plus `dist/*.dmg` and `*.zip`.
- Without a Mac (the maintainer often works from Windows), push and let CI build. Every push
  runs `.github/workflows/build.yml` on a macOS 26 runner, and the outcome lands on the
  branch `ci-results/<your-branch>`:

  ```sh
  git fetch origin ci-results/<branch>
  git show FETCH_HEAD:summary.txt          # status, commit, run link
  git show FETCH_HEAD:test-errors.txt      # compiler and test errors (build-errors.txt too)
  ```

- Words in the commit message switch on extra CI steps:
  - `[shots]` runs `scripts/ci-screenshots.sh`: a screenshot of every main window page, each
    panel tab, the widget HUD, Keep Awake on, the PC session and each of its device pages (demo PC), the Remote PC and
    mixer windows, and the reopen and migration checks. They land in `ci-results/<branch>/shots/`.
  - `[ui]` runs `scripts/ui-snapshot.sh`: the app writes down its own view tree and
    accessibility tree (`ui-snapshot/`). Use it for layout bugs that screenshots can't explain.
  - `[perf]` runs `scripts/ci-perf.sh`: a fixed timeline (idle, HUD shown, HUD toggled every
    0.25 s, menu bar panel opened and closed every 0.3 s) with the CPU use of Halcyon, Control
    Center and the WindowServer per phase (`perf/cpu.txt`), what the app thinks is on screen at
    the end of each phase (`perf/app-cpu.log`), and a `sample` call graph of each phase played
    in a launch of its own, with Halcyon's frames named (`perf/sample-*.txt`), and whether the
    HUD's dropped panels really go (`perf/hud-panels.txt`). It ends with the main window in
    front, stars twinkling and then still. Compare before and after a change.
- Changes only under `docs/`, `windows/` or `*.md` don't start the macOS build.
- Debug hooks for screenshots live in `Sources/Halcyon/DebugHooks.swift`
  (`HALCYON_DEBUG_*` environment variables), plus `HALCYON_MOCK=1` and `HALCYON_START_PAGE`.
  `HALCYON_DEBUG_PC_SESSION=demo` joins the PC session with a made-up PC.

## Where things are

| Path | What |
|---|---|
| `Sources/FanControlCore` | SMC access, sensors, fans, the helper client, `MockFanService` |
| `Sources/FanControlEngine` | Curves, mixing, hysteresis, profiles (pure Swift, unit tested) |
| `Sources/FanControlHelper` | `halcyon-helper`, the root daemon that writes fan speeds |
| `Sources/SystemMetrics` (+ `CSMART`) | CPU, GPU, memory, processes, disks, drive health |
| `Sources/HUDKit` | The widget HUD: overlay window, widget API, `GlobalHotKey`, `HotKeyRecorder` |
| `Sources/Integrations` | Widgets for other apps: Claude Code, Dev Tasks, Downloads, Spotify, Discord |
| `Sources/HalcyonAudio` | The Mac's per-app volume mixer (Core Audio process taps) |
| `Sources/HalcyonLink` | Encrypted LAN link to Halcyon Link on a Windows PC |
| `Sources/Halcyon` | The app: `HalcyonApp.swift` (scenes, AppDelegate), `Views/MainWindow.swift` (sidebar pages), `Panel/` (menu bar panel tabs), `Settings/`, `Overlay/` (built-in widgets), `KeepAwake/`, `Link/`, `Mixer/` |
| `windows/` | Halcyon Link for Windows (its own build, `windows.yml`) |
| `assets/brand/` | The logo: `halcyon-icon.svg` is the master for the app icon |
| `docs/` | `ARCHITECTURE.md`, `UI.md`, `PC_LINK.md`, `INTEGRATIONS.md` |

Adding a main window page: add a case to `SettingsPane` in `MainWindow.swift` (title, symbol,
group, keywords, and the `page(_:)` switch), then add it to the page list in
`scripts/ci-screenshots.sh`. Adding a panel tab: `PanelTab` in `Panel/MenuBarPanel.swift`,
and a row in Settings › Menu Bar. Adding a widget: implement `HUDWidget` and register it in
`Overlay/HUDSetup.swift`. A global shortcut: make a `GlobalHotKey(id:)` with an unused id
(1 is the HUD, 2 is Keep Awake).

## Things that bit us

- **A blank main window** came from `Text.fixedSize(horizontal: false, vertical: true)` in a
  banner: measured at zero width it asked for thousands of points of height. Don't put that
  modifier on wrapping text inside the window's pages; the detail column keeps
  `.frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)`.
- The widget registry isn't observable, so widgets are registered in the App's `init`, before
  any view can list them.
- Two targets merged into one module can clash on type names (it happened with `Sparkline`).
  Prefix feature-specific views (`PCSparkline`).
- The menu bar icon shows one image and one text (`StatusItemController.updateButton`), and
  changes them only when the shown text does.
- macOS 26 puts icons that don't fill the standard squircle inside a grey frame. The icon
  keeps the 824 pt body on the 1024 canvas with no outside shadow.
- **CPU when toggling (v0.2.1).** Icons from `NSWorkspace.icon(forFile:)` ask the icon
  service for pixels, over a blocking round trip, every time SwiftUI draws them: in a list
  that refreshes, draw them once with `NSImage.bitmap(points:)` (HUDKit). An implicit
  `.animation` on a value that changes every second redraws the window at the display's
  refresh rate; live numbers and meters don't animate. Every menu bar item change is work
  for Control Center too, so `MenuBarState` changes the text only on real moves. The HUD keeps
  its panels for two seconds after hiding and the menu bar panel stays active two seconds
  after closing, so pressing a shortcut or clicking the icon over and over reuses them.
  The menu bar icon and panel are plain AppKit (`Panel/StatusItemController.swift`), not
  `MenuBarExtra`, which rebuilt and laid out its window on every click: the panel is made once
  and only ordered in and out. Its views live on while it's closed, so state, environment
  values and `onChange` in there can't stop anything on close. The panel's open state comes from its window (`WindowVisibilityReader`)
  and goes straight to `AppModel.popoverVisible` and `PanelPresence`. When any of the model's
  visibility flags is wrongly on, every view that reads the model (the hidden main window too)
  redraws each second; `[perf]` runs log the flags at each phase.

- **Permissions asked again after every update** came from ad-hoc signing: macOS keys them to
  the signature's designated requirement, which was the build's own hash. Builds are now signed
  with one self-signed certificate (secret `MACOS_SIGNING_P12`, docs/SIGNING.md). Don't go back
  to `--sign -`, and don't change the bundle id or the certificate.

## The icon

Edit `assets/brand/halcyon-icon.svg`, then run `python3 scripts/make-icon.py` (needs Pillow
and Chrome, Edge or Chromium) to rebuild `Resources/AppIcon.icns` and `AppIcon.png`. The menu
bar glyph is drawn in code from the same outlines (`Views/BrandGlyph.swift`).

## Releasing

Push a tag `vX.Y.Z` from `main`; CI builds the universal app and publishes the GitHub
Release. If `docs/releases/vX.Y.Z.md` exists, it opens the release notes. Ask the maintainer
before tagging. Commits made by Claude end with a `Co-Authored-By` line; never put model
names in code, commits or pull requests.
