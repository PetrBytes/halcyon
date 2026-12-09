import HUDKit
import SwiftUI

// MARK: - Panel tab

/// The panel's Keep Awake tab: a big switch with the time left, the lengths to pick from, and
/// whether the display stays on.
struct AwakeTab: View {
    @AppStorage(KeepAwake.Keys.durationMinutes) private var durationMinutes = 0
    @AppStorage(KeepAwake.Keys.keepDisplayOn) private var keepDisplayOn = true
    @AppStorage(KeepAwake.Keys.lidClosed) private var lidClosed = false
    @AppStorage(KeepAwake.Keys.shortcutEnabled) private var shortcutEnabled = false
    @AppStorage(KeepAwake.Keys.shortcut) private var shortcutData = Data()

    private var awake: KeepAwake { .shared }

    var body: some View {
        VStack(spacing: 8) {
            PanelModule("Status", symbol: "power") {
                AwakeStatus()
            }
            PanelModule("For how long", symbol: "timer") {
                HStack(spacing: 4) {
                    ForEach(KeepAwake.durations, id: \.self) { minutes in
                        DurationChip(minutes: minutes,
                                     selected: awake.isActive ? awake.sessionMinutes == minutes : durationMinutes == minutes) {
                            durationMinutes = minutes
                            awake.turnOn(minutes: minutes)
                        }
                    }
                }
                Text("Pick a length to start. The switch and the shortcut use the last one you picked.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            PanelModule("Options", symbol: "slider.horizontal.3") {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Keep the display on").font(.callout)
                        Text("Off: the screen can still turn off, apps keep running.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Toggle("Keep the display on", isOn: $keepDisplayOn)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                Divider().opacity(0.5)
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Stay awake with the lid closed").font(.callout)
                        Text("Sleep from the Apple menu waits too.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Toggle("Stay awake with the lid closed", isOn: $lidClosed)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                if lidClosed, let note = awake.lidNote {
                    LidHelperNote(text: note)
                }
                Divider().opacity(0.5)
                HStack(spacing: 8) {
                    Image(systemName: "keyboard").foregroundStyle(.secondary).frame(width: 16)
                    if shortcutEnabled {
                        Text("Shortcut").font(.callout)
                        Spacer()
                        Text(KeepAwake.decode(shortcutData).display)
                            .font(.callout.monospaced().weight(.medium))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.panelTileFill))
                    } else {
                        Text("No shortcut yet").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("Set Up…") { AppDelegate.show(.keepAwake) }.controlSize(.small)
                    }
                }
            }
        }
    }
}

/// The big on/off button with what it's doing and until when.
struct AwakeStatus: View {
    private var awake: KeepAwake { .shared }

    var body: some View {
        let on = awake.isActive
        HStack(spacing: 12) {
            Button { awake.toggle() } label: {
                Image(systemName: on ? "sun.max.fill" : "moon.zzz.fill")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(on ? Color.white : Color.secondary)
                    .frame(width: 50, height: 50)
                    .background(Circle().fill(on ? AnyShapeStyle(Color.accentColor.gradient)
                                                 : AnyShapeStyle(Theme.panelTileFill)))
                    .overlay(Circle().strokeBorder(on ? Color.white.opacity(0.25) : Theme.border, lineWidth: 1))
                    .shadow(color: on ? Color.accentColor.opacity(0.45) : .clear, radius: 8)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(on ? "Let the Mac sleep again" : "Keep the Mac awake")
            .accessibilityLabel(on ? "Turn off Keep Awake" : "Turn on Keep Awake")

            VStack(alignment: .leading, spacing: 2) {
                Text(on ? "Keeping your Mac awake" : "Off").font(.callout.weight(.semibold))
                // Re-drawn once a minute while the panel is open, for the time left. The clock is
                // read here: the timeline's own date is the start of the minute, up to 59 s early.
                TimelineView(.everyMinute) { _ in
                    Text(detail(now: Date()))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Toggle("Keep Awake", isOn: Binding(get: { awake.isActive },
                                               set: { $0 ? awake.turnOn() : awake.turnOff() }))
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }

    private func detail(now: Date) -> String {
        if awake.isActive {
            if let left = awake.remainingText(now: now) { return awake.untilText + " · " + left }
            return awake.untilText
        }
        return awake.stopNote ?? "Your Mac sleeps as usual."
    }
}

/// Shown when "with the lid closed" can't be held: the helper is missing or out of date.
struct LidHelperNote: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
            Text(text)
            Spacer(minLength: 4)
            if let model = AppDelegate.shared?.model, model.installHelper != nil {
                Button("Install helper") { model.runHelperInstall() }
                    .controlSize(.small)
            }
        }
        .font(.caption)
        .foregroundStyle(Palette.warning)
    }
}

/// One length in the row of chips: "15m", "1h", "∞".
private struct DurationChip: View {
    let minutes: Int
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(KeepAwake.shortTitle(minutes: minutes))
                .font(.system(size: 12, weight: selected ? .bold : .medium, design: .rounded))
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.16) : hovering ? Theme.hoverFill : Theme.panelTileFill))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.5) : .clear, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(KeepAwake.title(minutes: minutes))
        .accessibilityLabel("Keep awake " + KeepAwake.title(minutes: minutes).lowercased())
    }
}

// MARK: - Settings page

/// Settings › Keep Awake.
struct KeepAwakePane: View {
    @AppStorage(KeepAwake.Keys.durationMinutes) private var durationMinutes = 0
    @AppStorage(KeepAwake.Keys.keepDisplayOn) private var keepDisplayOn = true
    @AppStorage(KeepAwake.Keys.shortcutEnabled) private var shortcutEnabled = false
    @AppStorage(KeepAwake.Keys.shortcut) private var shortcutData = Data()
    @AppStorage(KeepAwake.Keys.startAtLaunch) private var startAtLaunch = false
    @AppStorage(KeepAwake.Keys.lidClosed) private var lidClosed = false
    @AppStorage(KeepAwake.Keys.stopOnLowBattery) private var stopOnLowBattery = true
    @AppStorage(KeepAwake.Keys.lowBatteryPercent) private var lowBatteryPercent = 20
    @AppStorage(KeepAwake.Keys.menuBarIndicator) private var menuBarIndicator = true

    private var awake: KeepAwake { .shared }

    var body: some View {
        SettingsPage(title: "Keep Awake",
                     subtitle: "Stop your Mac from going to sleep on its own, for a while or until you turn it off.") {
            SettingsCard {
                AwakeStatus().padding(.vertical, 6)
                SettingsDivider()
                SettingsRow(symbol: "timer", title: "Length",
                            subtitle: "Used by the switch, the shortcut and when Halcyon starts.") {
                    Picker("Length", selection: $durationMinutes) {
                        ForEach(KeepAwake.durations, id: \.self) { minutes in
                            Text(KeepAwake.title(minutes: minutes)).tag(minutes)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsDivider()
                SettingsRow(symbol: "display", title: "Keep the display on",
                            subtitle: "On: the screen stays on, with no screen saver or lock. Off: only the Mac stays awake, and the screen can turn off while apps keep running.") {
                    RowSwitch(title: "Keep the display on", isOn: $keepDisplayOn)
                }
                SettingsDivider()
                SettingsRow(symbol: "laptopcomputer", title: "Stay awake with the lid closed",
                            subtitle: "Uses Halcyon's helper. Sleep from the Apple menu waits too, until Keep Awake turns off. Don't leave the Mac in a bag like this.") {
                    RowSwitch(title: "Stay awake with the lid closed", isOn: $lidClosed)
                }
                if lidClosed, let note = awake.lidNote {
                    LidHelperNote(text: note).padding(.leading, 42).padding(.bottom, 6)
                }
            }

            SettingsCard(title: "Shortcut") {
                SettingsRow(symbol: "keyboard", title: "Turn Keep Awake on or off from any app") {
                    RowSwitch(title: "Keyboard shortcut", isOn: $shortcutEnabled)
                }
                SettingsDivider()
                SettingsRow(symbol: "command", title: "Shortcut",
                            subtitle: "Click, then press the keys. It needs ⌘, ⌥ or ⌃, or a function key.") {
                    HotKeyRecorder(combo: Binding(get: { KeepAwake.decode(shortcutData) },
                                                  set: { shortcutData = KeepAwake.encode($0) }))
                }
                .disabled(!shortcutEnabled)
                if shortcutEnabled, let refused = awake.hotKey.refusedCombo {
                    RowNote(text: "macOS refused \(refused.display). Another app probably uses it: pick another.",
                            tint: Palette.warning, symbol: "exclamationmark.triangle")
                }
            }

            SettingsCard(title: "Automatic",
                         footer: "Keep Awake holds a power assertion, like the caffeinate command. It needs no permission, and macOS releases it when Halcyon quits. Closing the lid or choosing Sleep still puts the Mac to sleep, unless \"Stay awake with the lid closed\" is on: then the helper turns sleep off, and turns it back on within 90 seconds if Halcyon quits.") {
                SettingsRow(symbol: "power", title: "Turn on when Halcyon starts") {
                    RowSwitch(title: "Turn on when Halcyon starts", isOn: $startAtLaunch)
                }
                if KeepAwake.hasBattery {
                    SettingsDivider()
                    SettingsRow(symbol: "battery.25", title: "Turn off when the battery is low",
                                subtitle: "Only while running on battery, so the Mac can sleep before it runs out.") {
                        HStack(spacing: 8) {
                            Picker("Battery level", selection: $lowBatteryPercent) {
                                ForEach(KeepAwake.lowBatteryChoices, id: \.self) { Text("\($0)%").tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            .disabled(!stopOnLowBattery)
                            RowSwitch(title: "Turn off when the battery is low", isOn: $stopOnLowBattery)
                        }
                    }
                }
                SettingsDivider()
                SettingsRow(symbol: "sun.max", title: "Show a sun in the menu bar while it's on",
                            subtitle: "It takes the place of the Halcyon icon until Keep Awake turns off.") {
                    RowSwitch(title: "Show a sun in the menu bar", isOn: $menuBarIndicator)
                }
            }
        }
    }
}
