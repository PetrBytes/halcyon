import AppKit
import FanControlEngine
import SwiftUI
import SystemMetrics
import UniformTypeIdentifiers

// MARK: - General

struct GeneralPane: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(AppPreferences.showWindowAtLaunchKey) private var showWindowAtLaunch = true
    @AppStorage(Format.fahrenheitKey) private var fahrenheit = false
    @AppStorage(LivePace.key) private var livePace = LivePace.defaultSeconds
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var loginItemMessage: String?

    var body: some View {
        SettingsPage(title: "General") {
            SettingsCard {
                SettingsRow(symbol: "laptopcomputer", title: "Open at login",
                            subtitle: "Starts Halcyon when you log in, so your fan profile is always on.") {
                    RowSwitch(title: "Open at login", isOn: $launchAtLogin)
                }
                if let message = loginItemMessage {
                    HStack {
                        RowNote(text: message, tint: .orange)
                        if LaunchAtLogin.needsApproval {
                            Button("Open Login Items…") { LaunchAtLogin.openSystemSettings() }.controlSize(.small)
                        }
                    }
                }
                SettingsDivider()
                SettingsRow(symbol: "macwindow", title: "Show this window when Halcyon starts",
                            subtitle: "Turn off to start quietly in the menu bar.") {
                    RowSwitch(title: "Show this window when Halcyon starts", isOn: $showWindowAtLaunch)
                }
                SettingsDivider()
                SettingsRow(symbol: "thermometer.medium", title: "Temperature unit") {
                    Picker("Temperature unit", selection: $fahrenheit) {
                        Text("°C").tag(false)
                        Text("°F").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsDivider()
                SettingsRow(symbol: "timer", title: "Read sensors every",
                            subtitle: "How often temperatures are read and fan speeds adjusted.") {
                    Picker("Read sensors every", selection: $model.library.updateInterval) {
                        Text("0.5 seconds").tag(0.5)
                        Text("1 second").tag(1.0)
                        Text("2 seconds").tag(2.0)
                        Text("3 seconds").tag(3.0)
                        Text("5 seconds").tag(5.0)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsDivider()
                SettingsRow(symbol: "gauge.with.dots.needle.33percent", title: "Update live numbers",
                            subtitle: "How often the widgets, the menu bar panel and this window refresh what they show. Less often uses less power.") {
                    Picker("Update live numbers", selection: $livePace) {
                        Text("Every second").tag(1)
                        Text("Every 2 seconds").tag(2)
                        Text("Every 3 seconds").tag(3)
                        Text("Every 5 seconds").tag(5)
                    }
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: livePace) { _, _ in LivePace.apply() }
                }
            }

            SettingsCard(title: "Keyboard shortcuts") {
                shortcut("⌘1  ⌘2  ⌘3", "Fans, Curves and Sensors pages")
                SettingsDivider()
                shortcut("⌘,", "Settings")
                SettingsDivider()
                shortcut("⇧⌘B", "Boost: every fan to full speed, press again to stop")
                SettingsDivider()
                shortcut("⌥⌘P  ⌥⌘M", "Remote PC window and Mac Sound Mixer")
            }
        }
        .onChange(of: launchAtLogin) { _, on in setLaunchAtLogin(on) }
        .onAppear { refreshLoginItemMessage() }
    }

    private func shortcut(_ keys: String, _ action: String) -> some View {
        SettingsRow(symbol: "keyboard", title: action, tint: .secondary) {
            Text(keys)
                .font(.callout.monospaced().weight(.medium))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.hoverFill))
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        guard on != LaunchAtLogin.isEnabled else { refreshLoginItemMessage(); return }
        do {
            try LaunchAtLogin.set(on)
        } catch {
            loginItemMessage = "Couldn't change the login item: \(error.localizedDescription)"
        }
        launchAtLogin = LaunchAtLogin.isEnabled || LaunchAtLogin.needsApproval
        refreshLoginItemMessage()
    }

    private func refreshLoginItemMessage() {
        if LaunchAtLogin.needsApproval {
            loginItemMessage = "macOS needs you to allow Halcyon in System Settings › Login Items."
        } else if loginItemMessage?.hasPrefix("Couldn't") != true {
            loginItemMessage = nil
        }
    }
}

// MARK: - Appearance

struct AppearancePane: View {
    @AppStorage(ThemePreferences.appearanceKey) private var appearance = AppAppearance.system.rawValue
    @AppStorage(ThemePreferences.themeKey) private var themeID = AppTheme.defaultID
    @AppStorage(StarfieldPreferences.twinkleKey) private var twinkle = true

    var body: some View {
        let theme = AppTheme.named(themeID)
        let forcedDark = theme.forcesDark
        SettingsPage(title: "Appearance", subtitle: "Changes Halcyon's own window and panel, not the rest of your Mac.") {
            SettingsCard(title: "Mode") {
                HStack(spacing: 14) {
                    ForEach(AppAppearance.allCases) { mode in
                        AppearanceCard(mode: mode, selected: !forcedDark && mode.rawValue == appearance
                                       || forcedDark && mode == .dark)
                            .onTapGesture { appearance = mode.rawValue }
                    }
                }
                .disabled(forcedDark)
                if forcedDark {
                    RowNote(text: "The \(theme.name) theme is always dark.", symbol: "moon.fill").padding(.leading, -42)
                        .padding(.top, 8)
                }
            }
            SettingsCard(title: "Theme", footer: "A theme sets the accent colour used for highlights, meters and charts. Halcyon is the app's own look: a night sky, kingfisher blues and an orange for the main action.") {
                ThemePicker()
            }
            if theme.branded {
                SettingsCard(footer: "The stars twinkle only while Halcyon's window is in front, and never with Reduce Motion on. Off, they stay still.") {
                    SettingsRow(symbol: "sparkles", title: "Twinkling stars") {
                        RowSwitch(title: "Twinkling stars", isOn: $twinkle)
                    }
                }
            }
        }
    }
}

/// A large tile with a miniature window drawn in light, dark or both.
struct AppearanceCard: View {
    let mode: AppAppearance
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 8) {
            preview
                .frame(height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(hovering ? 0.3 : 0.15),
                                  lineWidth: selected ? 2.5 : 1))
            Text(mode.title)
                .font(.callout.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(selected ? Color.accentColor.opacity(0.08) : .clear))
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var preview: some View {
        switch mode {
        case .light: MiniWindow(dark: false)
        case .dark: MiniWindow(dark: true)
        case .system:
            HStack(spacing: 0) {
                MiniWindow(dark: false)
                MiniWindow(dark: true)
            }
        }
    }
}

/// A tiny window: traffic lights, a sidebar and a few lines of content.
private struct MiniWindow: View {
    let dark: Bool

    var body: some View {
        let desk = dark ? Color(white: 0.13) : Color(white: 0.86)
        let window = dark ? Color(white: 0.22) : Color.white
        let sidebar = dark ? Color(white: 0.28) : Color(white: 0.92)
        let line = dark ? Color(white: 0.45) : Color(white: 0.78)
        ZStack(alignment: .topLeading) {
            desk
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 3) {
                    Circle().fill(Color.red.opacity(0.85))
                    Circle().fill(Color.yellow.opacity(0.85))
                    Circle().fill(Color.green.opacity(0.85))
                }
                .frame(height: 5)
                .padding(5)
                HStack(alignment: .top, spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(sidebar).frame(width: 18)
                    VStack(alignment: .leading, spacing: 4) {
                        Capsule().fill(Color.accentColor).frame(width: 26, height: 4)
                        Capsule().fill(line).frame(width: 40, height: 3)
                        Capsule().fill(line).frame(width: 32, height: 3)
                    }
                    .padding(.top, 2)
                }
                .padding([.horizontal, .bottom], 5)
            }
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(window))
            .padding(.top, 14).padding(.leading, 12)
        }
    }
}

// MARK: - Menu bar

struct MenuBarPane: View {
    @AppStorage(AppPreferences.showMenuBarIconKey) private var showMenuBarIcon = true
    @AppStorage(AppPreferences.menuBarShowsRPMKey) private var menuBarShowsRPM = false
    @AppStorage(AppPreferences.hideFromDockKey) private var hideFromDock = false
    @AppStorage("panel.tab.system.shown") private var showSystemTab = true
    @AppStorage("panel.tab.disks.shown") private var showDisksTab = true
    @AppStorage("panel.tab.awake.shown") private var showAwakeTab = true

    var body: some View {
        SettingsPage(title: "Menu Bar", subtitle: "The icon in the menu bar and the panel it opens.") {
            SettingsCard {
                SettingsRow(symbol: "menubar.rectangle", title: "Show icon in the menu bar") {
                    RowSwitch(title: "Show icon in the menu bar", isOn: $showMenuBarIcon)
                }
                SettingsDivider()
                SettingsRow(symbol: "fanblades", title: "Show fan speed next to the temperature") {
                    RowSwitch(title: "Show fan speed", isOn: $menuBarShowsRPM)
                }
                .disabled(!showMenuBarIcon)
                SettingsDivider()
                SettingsRow(symbol: "dock.rectangle", title: "Hide from the Dock") {
                    RowSwitch(title: "Hide from the Dock", isOn: $hideFromDock)
                }
                if !showMenuBarIcon && hideFromDock {
                    RowNote(text: "Halcyon will keep running with no icons. To get back here, open it again from Applications, Spotlight or Launchpad.",
                            tint: .orange, symbol: "info.circle")
                } else {
                    RowNote(text: hideFromDock
                            ? "Halcyon stays out of the Dock. Use the menu bar icon to open this window."
                            : showMenuBarIcon
                                ? "Halcyon is in the Dock only while this window is open."
                                : "With the menu bar icon hidden, Halcyon stays in the Dock.")
                }
            }

            SettingsCard(title: "Panel tabs",
                         footer: "Each tab has a customize button in the panel to pick what it shows. Hidden tabs and closed panels use no CPU: nothing is measured while you can't see it.") {
                SettingsRow(symbol: "fanblades", title: "Fans", subtitle: "Temperatures, fan speeds, profile and boost. Always shown.") {
                    RowSwitch(title: "Fans", isOn: .constant(true)).disabled(true)
                }
                SettingsDivider()
                SettingsRow(symbol: "cpu", title: "System", subtitle: "CPU and GPU usage, per-core load, busiest apps, memory pressure.") {
                    RowSwitch(title: "System", isOn: $showSystemTab)
                }
                SettingsDivider()
                SettingsRow(symbol: "internaldrive", title: "Disks", subtitle: "Disk space, live read and write speed, drive health, eject.") {
                    RowSwitch(title: "Disks", isOn: $showDisksTab)
                }
                SettingsDivider()
                SettingsRow(symbol: "sun.max", title: "Keep Awake", subtitle: "Keep the Mac awake for a while or until you turn it off.") {
                    RowSwitch(title: "Keep Awake", isOn: $showAwakeTab)
                }
            }
        }
    }
}

// MARK: - Profiles

struct ProfilesPane: View {
    @EnvironmentObject var model: AppModel
    @State private var renaming: UUID?
    @State private var renameText = ""

    var body: some View {
        SettingsPage(title: "Profiles", subtitle: "A profile is a full set of fan modes and curves. Switch between them from the panel or the toolbar.") {
            SettingsCard {
                ForEach(model.library.profiles) { p in
                    let active = p.id == model.activeProfile.id
                    HStack(spacing: 12) {
                        IconTile(symbol: active ? "checkmark.circle.fill" : "circle", tint: active ? .accentColor : .secondary)
                            .onTapGesture { model.selectProfile(p.id) }
                        if renaming == p.id {
                            TextField("Name", text: $renameText).textFieldStyle(.roundedBorder)
                                .onSubmit { commitRename(p.id) }
                            Button("Done") { commitRename(p.id) }
                        } else {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).fontWeight(active ? .semibold : .regular)
                                Text("\(p.curves.count) curve\(p.curves.count == 1 ? "" : "s")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !active { Button("Use") { model.selectProfile(p.id) } }
                            Button("Rename") { renaming = p.id; renameText = p.name }
                            Button("Delete", role: .destructive) { model.deleteProfile(p.id) }
                                .disabled(model.library.profiles.count <= 1)
                        }
                    }
                    .controlSize(.small)
                    .padding(.vertical, 7)
                    if p.id != model.library.profiles.last?.id { SettingsDivider() }
                }
            }
            HStack {
                Button("New Profile") { model.addProfile() }
                Button("Duplicate Current") { model.duplicateActiveProfile() }
                Spacer()
                Button("Import…") { importProfile() }
                Button("Export Current…") { exportProfile() }
            }
            Text("Saved in ~/Library/Application Support/Halcyon/profiles.json")
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private func commitRename(_ id: UUID) {
        let name = renameText.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty, let i = model.library.profiles.firstIndex(where: { $0.id == id }) {
            model.library.profiles[i].name = name
        }
        renaming = nil
    }

    private func importProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.importProfile(from: url) }
    }

    private func exportProfile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = model.activeProfile.name + ".json"
        if panel.runModal() == .OK, let url = panel.url { model.exportActiveProfile(to: url) }
    }
}

// MARK: - Safety and alerts

struct SafetyPane: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(TemperatureAlerts.thresholdKey) private var alertTemperature = 0.0
    @State private var alertMessage: String?

    var body: some View {
        SettingsPage(title: "Safety and Alerts") {
            SettingsCard(title: "Emergency speed",
                         footer: "Applies to the current profile. When Halcyon quits, every fan is handed back to macOS automatically, and the helper does the same if Halcyon stops responding.") {
                LabeledSlider(
                    title: "Emergency at",
                    value: Binding(get: { model.activeProfile.emergencyTemperature },
                                   set: { model.activeProfile.emergencyTemperature = $0 }),
                    range: 70...105, step: 1,
                    format: { Format.tempPrecise($0) },
                    help: "If any sensor reaches this temperature, every fan Halcyon controls goes to full speed.")
            }

            SettingsCard(title: "Notifications") {
                SettingsRow(symbol: "bell.badge", title: "Notify me when any sensor reaches",
                            subtitle: alertTemperature > 0
                                ? "One notification, then another only after it cools \(Format.tempDelta(TemperatureAlerts.rearmBelow).replacingOccurrences(of: ".0", with: "")) below the limit."
                                : nil) {
                    Picker("Notify me when any sensor reaches", selection: Binding(
                        get: { alertTemperature },
                        set: { v in
                            alertTemperature = v
                            if v > 0 { Task { alertMessage = await TemperatureAlerts.requestPermission() } }
                        })) {
                        Text("Off").tag(0.0)
                        ForEach([80.0, 85, 90, 95, 100], id: \.self) { t in Text(Format.tempPrecise(t)).tag(t) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if let alertMessage {
                    RowNote(text: alertMessage, tint: .orange)
                } else if alertTemperature > 0 {
                    HStack {
                        Spacer()
                        Button("Send Test Notification") {
                            TemperatureAlerts.post(title: "Halcyon", body: "Temperature alerts are working.")
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }
}

// MARK: - Updates

struct UpdatesPane: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        SettingsPage(title: "Updates") {
            SettingsCard(footer: "Updates come from Halcyon's GitHub releases. Each download is checked against its published SHA-256 before it's installed.") {
                UpdateSettings(updater: model.updater)
            }
        }
    }
}

struct UpdateSettings: View {
    @ObservedObject var updater: Updater
    @AppStorage(Updater.autoCheckKey) private var autoCheck = true

    var body: some View {
        SettingsRow(symbol: "arrow.triangle.2.circlepath", title: "Check for updates automatically",
                    subtitle: "Once a day, in the background.") {
            RowSwitch(title: "Check for updates automatically", isOn: $autoCheck)
        }
        SettingsDivider()
        SettingsRow(symbol: "shippingbox", title: status, subtitle: "You have version \(updater.currentVersion).") {
            if case .available(let r) = updater.state {
                Button("Install \(r.version) and Relaunch") { updater.install(r) }.buttonStyle(.prominentPremium)
            } else {
                Button("Check Now") { updater.check() }
                    .disabled(updater.state == .checking || isInstalling)
            }
        }
    }

    private var isInstalling: Bool { if case .installing = updater.state { return true } else { return false } }

    private var status: String {
        switch updater.state {
        case .idle: return "Halcyon \(updater.currentVersion)"
        case .checking: return "Checking…"
        case .upToDate: return "You're up to date"
        case .available(let r): return "Version \(r.version) is available"
        case .installing(let m): return m
        case .failed(let m): return m
        }
    }
}

// MARK: - About and helper

struct AboutPane: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        SettingsPage(title: "About and Helper") {
            SettingsCard {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Halcyon").font(.system(size: 22, weight: .semibold, design: .rounded))
                        Text("Version \(model.updater.currentVersion)").foregroundStyle(.secondary)
                        Text("Free and open source, MIT License.").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Link("GitHub", destination: URL(string: "https://github.com/\(Updater.repo)")!)
                }
            }

            SettingsCard(title: "This Mac") {
                DetailRow(title: "Chip", value: SystemInfo.chipName)
                DetailRow(title: "Model", value: SystemInfo.modelIdentifier)
                DetailRow(title: "Memory", value: Format.bytes(SystemInfo.physicalMemory, binary: true))
                if SystemInfo.performanceCores > 0 {
                    DetailRow(title: "Cores", value: "\(SystemInfo.performanceCores) performance, \(SystemInfo.efficiencyCores) efficiency")
                } else {
                    DetailRow(title: "Cores", value: "\(SystemInfo.logicalCores)")
                }
                DetailRow(title: "Fans", value: "\(model.fans.count)")
            }

            SettingsCard(title: "Fan control helper",
                         footer: "Changing fan speeds needs a small helper that runs as root. It only accepts fan commands, gives fans back to macOS if Halcyon stops, and you can remove it here at any time.") {
                SettingsRow(symbol: model.canControlFans ? "checkmark.shield" : "lock.shield",
                            title: model.isMock ? "Demo mode: simulated hardware"
                                : model.canControlFans ? "Helper connected" : "Helper not installed",
                            tint: model.canControlFans ? .green : .orange) {
                    if !model.isMock {
                        HStack(spacing: 6) {
                            Button(model.canControlFans ? "Reinstall…" : "Install…") { model.runHelperInstall() }
                                .disabled(model.helperBusy)
                            Button("Uninstall…", role: .destructive) { model.runHelperUninstall() }
                                .disabled(model.helperBusy)
                        }
                    }
                }
            }
        }
    }
}
