# The app (UI) and the control engine

## Targets

- `FanControlEngine` (library, pure Swift, unit tested): curves, mixing, hysteresis,
  smoothing, profiles and the JSON store. It knows nothing about SwiftUI or the SMC.
- `Halcyon` (executable): the SwiftUI menu bar app. It reads hardware through
  `FanService` (from `FanControlCore`), runs `CurveController` once per update, and sends the
  resulting commands back to the service.

## How a fan speed is decided (each update, default once per second)

1. Read every sensor and fan from the `FanService` (on a background queue, never the UI thread).
2. For each curve in the active profile:
   - **Mix**: combine its sensors into one temperature with max, average or min.
   - **Hysteresis**: if the temperature rose, use it right away. If it fell, ignore the drop
     until it is at least `hysteresis` °C below the last accepted value.
   - **Curve lookup**: linear interpolation between points gives a speed in percent
     (0 % = fan minimum RPM, 100 % = fan maximum RPM). Flat before the first and after the last point.
   - **Smoothing**: the output moves toward that target exponentially with time constant
     `responseTime` seconds (after one time constant it has covered about 63 % of the gap).
3. For each fan: Auto → hand back to macOS. Fixed → fixed percent. Curve → that curve's output.
   If a curve has no readable sensors, its fans fall back to Auto (fail safe).
4. **Emergency**: if any sensor is at or above the profile's emergency temperature, every
   fan that isn't on Auto goes to 100 %.
5. Commands are only re-sent when they change by 25 RPM or more, when the fan's real mode
   disagrees, or every 5 s as a keep-alive for the helper's watchdog.

On quit the app calls `setAllAuto()`.

## Files

- Profiles: `~/Library/Application Support/Halcyon/profiles.json` (written 0.5 s after
  the last change). Single profiles can be exported/imported as JSON from Settings.
- App preferences (show window at launch, RPM in menu bar): `UserDefaults`.
- Open at login uses `SMAppService.mainApp` (macOS 13+).

## The look

The default theme, Halcyon, takes its colours from the kingfisher in the app icon (`Brand` in
`Views/Brand.swift`): a night-blue backdrop with stars, the wing blues for selection, meters
and icon chips, and the bird's orange for the one call to action on a page (buttons styled
`.prominentPremium`). The other themes in Settings › Appearance keep the system look with an
accent colour of their own.

- `Backdrop` draws the night sky behind the main window, the Remote PC and mixer windows and,
  without twinkling, the menu bar panel. Each star is a small Core Animation layer. The few
  that twinkle are animated by the render server at about ten frames a second, and only while
  their window is the key window and on screen with Reduce Motion off. "Twinkling stars" in
  Settings › Appearance turns it off.
- `CardSurface` is every card's fill and edge, `IconChip` the icon of each page header,
  `HeroState` the welcome on an empty page (no curves yet, no PC paired).
- A view that looks different under the Halcyon theme reads `@Environment(\.branded)`.

## Trying the UI without hardware

Run with `--mock` or `HALCYON_MOCK=1` to use `MockFanService`:

```sh
swift run Halcyon --mock
```

## Screenshots (demo mode)

| Fans | Curve editor |
|---|---|
| ![Fans](screenshots/fans.jpg) | ![Curves](screenshots/curves.jpg) |
| **Sensors** | **Settings** |
| ![Sensors](screenshots/sensors.jpg) | ![Settings](screenshots/settings.jpg) |
| **Activity** | **Widgets** |
| ![Activity](screenshots/activity.jpg) | ![Widgets](screenshots/widgets.jpg) |

| Menu bar panel | Disks tab | Keep Awake tab |
|---|---|---|
| ![Panel](screenshots/panel.jpg) | ![Disks](screenshots/panel-disks.jpg) | ![Keep Awake](screenshots/keep-awake.jpg) |

CI takes these on every push with `[shots]` in the commit message (`scripts/ci-screenshots.sh`).
