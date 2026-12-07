# Handoff: menu bar panel and Settings window redesign (WIP)

The cloud thread "Rebrand and redesign as monitor suite" stopped on 2026-12-07 when the work moved
to the PC. Delete this file once the pull request is open.

## Done

- Rebrand to Halcyon (app, bundle id, helper, release script): committed, CI green (a3a624f).
- `SystemMetrics` target plus `CSMART` (NVMe SMART in C): `CPUMonitor`, `GPUMonitor`, `MemoryMonitor`,
  `ProcessMonitor`, `DiskMonitor` (all `.shared`, `@MainActor @Observable`) and `SystemInfo`. A monitor
  samples only while a view demands it (`.task { await X.shared.demand() }`, or `.sampling(X.shared)`
  in the panel). Tests in `Tests/SystemMetricsTests` pass on CI (dbdfd9a).
- The WIP commit that adds this file (pushed with `[skip ci]`, never compiled):
  - `Sources/Halcyon/Panel/`: `MenuBarPanel.swift` (icon tab strip Fans / System / Disks, per-tab
    options menu, footer, update callout; monitors run only while the popover is visible),
    `FansTab.swift`, `SystemTab.swift` (temperatures, CPU and GPU with sparklines, per-core grid,
    top apps with Quit / Force Quit, memory pressure, uptime), `DisksTab.swift` (volume chips, usage,
    read and write speeds, SMART, eject), `PanelKit.swift` (shared views such as `PanelModule`,
    `Sparkline`, `ChartBox`, `UsageRow`, `StatTile`, `AppIconCache`).
  - `Sources/Halcyon/Settings/`: `SettingsKit.swift` (`SettingsPage`, `SettingsCard`, `SettingsRow`)
    and `Panes.swift` (General, Appearance, Menu Bar, Profiles, Safety, Updates, About).
  - `Views/MainWindow.swift` rewritten: `SettingsPane` enum, grouped collapsible sidebar with
    `.searchable`, and `Navigator` now uses `SettingsPane`.
  - `Views/Formatting.swift`: `Format.bytes/rate/load/processCPU/duration/count` and `loadColor`.

## Left to do, in order

1. `HalcyonApp.swift`: replace `MenuBarView()` with `MenuBarPanel(model: appDelegate.model)` and keep
   the existing modifiers. Change `AppDelegate.show(_ page: MainWindow.Page)` to
   `show(_ pane: SettingsPane)` (`shared?.nav.go(pane)`). The Settings… command opens `.general`, and
   the ⌘1–⌘3 commands loop over `SettingsPane.shortcutPanes` and use `pane.title`.
2. Delete `Views/MenuBarView.swift` and `Views/SettingsView.swift`. Their types (`MenuBarLabel`,
   `BoostButton`, `UpdateSettings`) now live in `Panel/` and `Settings/Panes.swift`, so they would be
   duplicates.
3. Grep for `MainWindow.Page`, `.settings`, `nav.page`, `SettingsView` and `MenuBarView`, and fix
   what is left. `CurvesView.swift` line 56 still uses the deprecated one-parameter `onChange`.
4. Overlay branch `claude/project-thread-qlo49h` (PR 6, stacked on this branch): `MainWindow` already
   shows `WidgetsSettingsPane()` for `.widgets`, and that type comes from the overlay branch, so merge
   it in (or add a temporary stub). The overlay thread asked to keep that type name, to add its
   `ActivityView()` (`Sources/Halcyon/Activity/ActivityView.swift`) as a pane next to Widgets in the
   Overlay group (a new `SettingsPane.activity` case), to drop its `MainWindow.Page.activity` and
   `.widgets` cases, and to keep `HUDSetup.openSettings` calling `AppDelegate.show(.widgets)`, which
   works once `show` takes a `SettingsPane`.
5. Push and read CI: `git fetch origin ci-results/claude/project-thread-3xcxwl && git show
   FETCH_HEAD:summary.txt` (also `build-errors.txt`), or the full job log with
   `gh api repos/PetrBytes/mac-fan-control/actions/jobs/<job id>/logs`. The package builds in Swift 5
   mode, where a nonisolated synchronous context can't call a `@MainActor` synchronous function.
6. Update `docs/UI.md`, `docs/ARCHITECTURE.md` and the README, then open the pull request to `main`.
   The overlay PR retargets to `main` after that.
7. Rename the repo to `PetrBytes/halcyon` after the pull requests merge and before the first Halcyon
   release (`Updater.repo` already points there). Renaming earlier cuts cloud sessions off, because
   their GitHub access is scoped by repo name. Old v0.1.x builds can't auto-update to Halcyon (new
   bundle id), so the release notes should tell people to install it by hand.

## Adding a panel tab (for example Sound)

Add a `PanelTab` case (title and symbol), a switch arm in `MenuBarPanel`, and a toggle in
`PanelTabOptions` and `MenuBarPane` (key `panel.tab.<raw>.shown`).
