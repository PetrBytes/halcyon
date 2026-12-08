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

The default theme, Halcyon, takes its colours from the kingfisher in the app icon: a
night-blue backdrop with stars, the wing blues for selection, meters and icon chips, and the
bird's orange for the one call to action on a page (buttons styled `.prominentPremium`).
Midnight is the same design on a deep indigo with a periwinkle accent and no stars. The light
themes keep the system look with an accent colour of their own.

### Tokens: where every colour comes from

- `Palette` (`Sources/HUDKit/Palette.swift`) holds every colour, in Display P3: the kingfisher
  colours, Midnight's, the status colours (`good`, `caution`, `warning`, `critical`, with
  light-mode variants), the data series (`incoming`/`outgoing` for download/upload and disk
  read/write, `gpu`, `memory`, `efficiency`) and `Palette.temperature(_:)`. It lives in HUDKit so
  the app, the widgets (`Integrations`) and the PC session share it. Don't write `.green`,
  `.orange` or `Color(red:)` in a view: take a token, the theme's accent (`Color.accentColor`),
  or the widget appearance's `meter`.
- `AppTheme` (`Views/Appearance.swift`) is a theme: its accent and the light and deep ends of
  it, its `canvas` (the dark themes' backdrop colour, glow and stars), and the fills every view
  shares: `chipFill` (icon chips, switched-on quick actions), `meterGradient`, `ctaFill` (the
  call to action) and `warmFill` (Boost), plus `hud`, the widgets' `HUDAppearance`.
  Views read it with `@Environment(\.appTheme)`, set by `.themed()`.
- `Theme` (`Views/Theme.swift`) holds the measurements (radii, spacing) and the shared views:
  `CardSurface` is every card's, tile's and module's fill and edge (one device pixel wide),
  `PillPicker` every segmented choice, `OverlayScrollers` keeps every scroll bar thin and
  floating, `SearchBox` every search field, `PremiumButtonStyle`
  every button, `MeterBar` every meter, `PageHeader` every page's title.

### The canvas

- Under a theme with a canvas (Halcyon, Midnight), `Backdrop` draws it behind the main window
  (detail and sidebar), the Remote PC and mixer windows, the menu bar panel and the quick menu.
  The window's own background is set to the canvas colour too (`WindowCanvasColor`), and the
  main window hides the toolbar's background, so neither the title bar nor the sidebar shows
  the system's grey. Lists, forms and tables call `.seeThroughUnderTheme()`.
- The Halcyon stars are small Core Animation layers. The few that twinkle are animated by the
  render server at about ten frames a second, and only while their window is the key window
  and on screen with Reduce Motion off. "Twinkling stars" in Settings › Appearance turns it off.
- `IconChip` is the icon of each page header, `HeroState` the welcome on an empty page (no
  curves yet, no PC paired).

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
