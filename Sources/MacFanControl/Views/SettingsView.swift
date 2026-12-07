import AppKit
import FanControlEngine
import SwiftUI
import UniformTypeIdentifiers

/// Profiles, safety, startup and update settings.
struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(AppPreferences.showWindowAtLaunchKey) private var showWindowAtLaunch = true
    @AppStorage(AppPreferences.menuBarShowsRPMKey) private var menuBarShowsRPM = false
    @AppStorage(AppPreferences.showMenuBarIconKey) private var showMenuBarIcon = true
    @AppStorage(AppPreferences.hideFromDockKey) private var hideFromDock = false
    @AppStorage(Format.fahrenheitKey) private var fahrenheit = false
    @AppStorage(TemperatureAlerts.thresholdKey) private var alertTemperature = 0.0
    @State private var alertMessage: String?
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var loginItemMessage: String?
    @State private var renaming: UUID?
    @State private var renameText = ""

    var body: some View {
        Form {
            Section("Appearance") {
                LabeledContent("Theme") { ThemePicker() }
                LabeledContent("Appearance") { AppearancePicker() }
                Picker("Temperature unit", selection: $fahrenheit) {
                    Text("Celsius (°C)").tag(false)
                    Text("Fahrenheit (°F)").tag(true)
                }
            }

            Section("Profiles") {
                ForEach(model.library.profiles) { p in
                    HStack {
                        Image(systemName: p.id == model.activeProfile.id ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(Color.accentColor)
                            .onTapGesture { model.selectProfile(p.id) }
                        if renaming == p.id {
                            TextField("Name", text: $renameText, onCommit: { commitRename(p.id) })
                                .textFieldStyle(.roundedBorder)
                            Button("Done") { commitRename(p.id) }
                        } else {
                            Text(p.name)
                            Text("\(p.curves.count) curve\(p.curves.count == 1 ? "" : "s")")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if p.id != model.activeProfile.id {
                                Button("Use") { model.selectProfile(p.id) }
                            }
                            Button("Rename") { renaming = p.id; renameText = p.name }
                            Button("Delete", role: .destructive) { model.deleteProfile(p.id) }
                                .disabled(model.library.profiles.count <= 1)
                        }
                    }
                }
                HStack {
                    Button("New Profile") { model.addProfile() }
                    Button("Duplicate Current") { model.duplicateActiveProfile() }
                    Spacer()
                    Button("Import…") { importProfile() }
                    Button("Export Current…") { exportProfile() }
                }
            }

            Section("Safety") {
                LabeledSlider(
                    title: "Emergency at",
                    value: Binding(get: { model.activeProfile.emergencyTemperature },
                                   set: { model.activeProfile.emergencyTemperature = $0 }),
                    range: 70...105, step: 1,
                    format: { Format.tempPrecise($0) },
                    help: "If any sensor reaches this temperature, every fan this app controls goes to full speed. Applies to the current profile.")
                Text("When the app quits, every fan is handed back to macOS automatically.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Alerts") {
                Picker("Notify me when any sensor reaches", selection: Binding(
                    get: { alertTemperature },
                    set: { v in
                        alertTemperature = v
                        if v > 0 { Task { alertMessage = await TemperatureAlerts.requestPermission() } }
                    })) {
                    Text("Off").tag(0.0)
                    ForEach([80.0, 85, 90, 95, 100], id: \.self) { t in Text(Format.tempPrecise(t)).tag(t) }
                }
                if let alertMessage {
                    Text(alertMessage).font(.caption).foregroundStyle(.orange)
                } else if alertTemperature > 0 {
                    HStack {
                        Text("You'll get one notification, then another only after it cools \(Format.tempDelta(TemperatureAlerts.rearmBelow).replacingOccurrences(of: ".0", with: "")) below the limit.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Send Test") {
                            TemperatureAlerts.post(title: "Mac Fan Control", body: "Temperature alerts are working.")
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("Startup") {
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { on in setLaunchAtLogin(on) }
                if let msg = loginItemMessage {
                    HStack {
                        Text(msg).font(.caption).foregroundStyle(.orange)
                        if LaunchAtLogin.needsApproval {
                            Button("Open Login Items…") { LaunchAtLogin.openSystemSettings() }
                        }
                    }
                }
                Toggle("Show this window when the app starts", isOn: $showWindowAtLaunch)
            }

            Section("General") {
                Picker("Update every", selection: $model.library.updateInterval) {
                    Text("0.5 seconds").tag(0.5)
                    Text("1 second").tag(1.0)
                    Text("2 seconds").tag(2.0)
                    Text("3 seconds").tag(3.0)
                    Text("5 seconds").tag(5.0)
                }
            }

            Section("Menu bar and Dock") {
                Toggle("Show icon in the menu bar", isOn: $showMenuBarIcon)
                Toggle("Show fan RPM in the menu bar", isOn: $menuBarShowsRPM)
                    .disabled(!showMenuBarIcon)
                Toggle("Hide from the Dock", isOn: $hideFromDock)
                if !showMenuBarIcon && hideFromDock {
                    Label("Mac Fan Control will keep running in the background with no icons. To get back here, open it again from Applications, Spotlight or Launchpad.",
                          systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.orange)
                } else {
                    Text(hideFromDock
                         ? "The app stays out of the Dock. Use the menu bar icon to open this window."
                         : showMenuBarIcon
                            ? "The app is in the Dock only while this window is open."
                            : "With the menu bar icon hidden, the app stays in the Dock.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Updates") {
                UpdateSettings(updater: model.updater)
            }

            Section("About") {
                HStack {
                    Text(model.isMock ? "Running with simulated hardware (demo mode)."
                                      : (model.canControlFans ? "Fan control helper: connected"
                                                              : "Fan control helper: not installed"))
                    Spacer()
                    if !model.isMock {
                        Button(model.canControlFans ? "Reinstall Helper…" : "Install Helper…") { model.runHelperInstall() }
                            .disabled(model.helperBusy)
                        Button("Uninstall Helper…", role: .destructive) { model.runHelperUninstall() }
                            .disabled(model.helperBusy)
                    }
                }
                Text("Profiles are saved in ~/Library/Application Support/MacFanControl/profiles.json")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .buttonStyle(.premium)
        .navigationTitle("Settings")
        .onAppear { refreshLoginItemMessage() }
    }

    private func commitRename(_ id: UUID) {
        let name = renameText.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty, let i = model.library.profiles.firstIndex(where: { $0.id == id }) {
            model.library.profiles[i].name = name
        }
        renaming = nil
    }

    private func setLaunchAtLogin(_ on: Bool) {
        guard on != LaunchAtLogin.isEnabled else { refreshLoginItemMessage(); return }
        do {
            try LaunchAtLogin.set(on)
        } catch {
            loginItemMessage = "Couldn't change login item: \(error.localizedDescription)"
        }
        launchAtLogin = LaunchAtLogin.isEnabled || LaunchAtLogin.needsApproval
        refreshLoginItemMessage()
    }

    private func refreshLoginItemMessage() {
        if LaunchAtLogin.needsApproval {
            loginItemMessage = "macOS needs you to allow Mac Fan Control in System Settings › Login Items."
        } else if loginItemMessage?.hasPrefix("Couldn't") != true {
            loginItemMessage = nil
        }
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

struct UpdateSettings: View {
    @ObservedObject var updater: Updater
    @AppStorage(Updater.autoCheckKey) private var autoCheck = true

    var body: some View {
        Toggle("Check for updates automatically", isOn: $autoCheck)
        HStack {
            Text(status).foregroundStyle(.secondary)
            Spacer()
            if case .available(let r) = updater.state {
                Button("Install \(r.version) and Relaunch") { updater.install(r) }
            } else {
                Button("Check Now") { updater.check() }
                    .disabled(updater.state == .checking || isInstalling)
            }
        }
    }

    private var isInstalling: Bool { if case .installing = updater.state { return true } else { return false } }

    private var status: String {
        switch updater.state {
        case .idle: return "Version \(updater.currentVersion)"
        case .checking: return "Checking…"
        case .upToDate: return "Version \(updater.currentVersion) is the latest."
        case .available(let r): return "Version \(r.version) is available."
        case .installing(let m): return m
        case .failed(let m): return m
        }
    }
}
