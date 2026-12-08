import HUDKit
import SwiftUI

/// Settings › Widgets: the HUD shortcut and look, arranging widgets on screen (edit mode is only
/// reachable from here, in the app window), and each widget's on/off switch, feature toggles,
/// own settings and a live preview.
struct WidgetsSettingsPane: View {
    /// Set before opening the pane to expand one widget (a widget's "Set up" button).
    /// `HALCYON_DEBUG_WIDGET=<id>` sets it at launch, for CI screenshots.
    static var focusedWidget: String? = ProcessInfo.processInfo.environment["HALCYON_DEBUG_WIDGET"]

    @Bindable private var store = HUDStore.shared
    private var hud: HUDController { .shared }
    @State private var expanded: String?

    var body: some View {
        SettingsPage(title: "Widgets",
                     subtitle: "Small panels that float above every app. Clicks go straight through them.") {
            SettingsCard(footer: "Arranging only happens from here: drag the widgets on screen, then press Done or Esc.") {
                SettingsRow(symbol: "square.grid.2x2", title: "Widget HUD",
                            subtitle: "Turn off to free the shortcut and hide every widget.") {
                    RowSwitch(title: "Widget HUD", isOn: $store.settings.isEnabled)
                }
                SettingsDivider()
                SettingsRow(symbol: "keyboard", title: "Shortcut") {
                    HotKeyRecorder(combo: $store.settings.hotKey)
                }
                if store.settings.isEnabled, let refused = GlobalHotKey.shared.refusedCombo,
                   refused == store.settings.hotKey {
                    RowNote(text: "macOS didn't accept \(refused.display). Another app probably uses it, so pick a different shortcut.",
                            tint: .orange)
                }
                SettingsDivider()
                SettingsRow(symbol: "hand.tap", title: "When pressed",
                            subtitle: "Show or hide with each press, or show only while the keys are held.") {
                    Picker("When pressed", selection: $store.settings.activation) {
                        Text("Show or hide").tag(HUDSettings.Activation.toggle)
                        Text("While held").tag(HUDSettings.Activation.hold)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsDivider()
                SettingsRow(symbol: "power", title: "Show widgets when Halcyon opens") {
                    RowSwitch(title: "Show widgets when Halcyon opens", isOn: $store.settings.showAtLaunch)
                }
                SettingsDivider()
                HStack(spacing: 8) {
                    Button(hud.isEditing ? "Done Arranging" : "Arrange Widgets on Screen…") {
                        hud.isEditing ? hud.endEditing() : hud.beginEditing()
                    }
                    .buttonStyle(.prominentPremium)
                    Button(hud.isVisible ? "Hide Widgets" : "Show Widgets") { hud.toggle() }
                        .buttonStyle(.premium)
                        .disabled(hud.isEditing || !store.settings.isEnabled)
                    Spacer()
                }
                .padding(.top, 10)
            }

            SettingsCard(title: "Look") {
                SettingsRow(symbol: "circle.lefthalf.filled", title: "Opacity") {
                    Slider(value: $store.settings.opacity, in: 0.3...1).frame(width: 200)
                }
                SettingsDivider()
                SettingsRow(symbol: "cursorarrow.motionlines", title: "Fade when the pointer comes near") {
                    RowSwitch(title: "Fade when the pointer comes near", isOn: $store.settings.fadeNearCursor)
                }
                if store.settings.fadeNearCursor {
                    SettingsDivider()
                    SettingsRow(symbol: "ruler", title: "Fade starts") {
                        HStack {
                            Slider(value: $store.settings.fadeDistance, in: 30...260).frame(width: 200)
                            Text("\(Int(store.settings.fadeDistance)) pt").monospacedDigit()
                                .foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                        }
                    }
                }
                SettingsDivider()
                SettingsRow(symbol: "paintpalette", title: "Appearance") {
                    Picker("Appearance", selection: $store.settings.appearance) {
                        Text("Dark glass").tag(HUDSettings.Appearance.dark)
                        Text("Light glass").tag(HUDSettings.Appearance.light)
                        Text("Match the system").tag(HUDSettings.Appearance.system)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsDivider()
                SettingsRow(symbol: "display", title: "Show on") {
                    Picker("Show on", selection: $store.settings.display) {
                        Text("The display with the pointer").tag(HUDSettings.Display.withCursor)
                        Text("The main display").tag(HUDSettings.Display.main)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsDivider()
                SettingsRow(symbol: "eye.slash", title: "Hide from screenshots and screen sharing") {
                    RowSwitch(title: "Hide widgets from screenshots and screen sharing",
                              isOn: $store.settings.hideFromScreenCapture)
                }
            }

            ScrollViewReader { proxy in
                SettingsCard(title: "Widgets",
                             footer: "A widget only reads data while it is on screen, so hidden widgets cost nothing.") {
                    ForEach(Array(WidgetRegistry.shared.kinds.enumerated()), id: \.element.id) { index, kind in
                        if index > 0 { SettingsDivider() }
                        WidgetSettingsRow(kind: kind, expanded: $expanded)
                            .padding(.vertical, 6)
                            .id(kind.id)
                    }
                }
                .onAppear {
                    guard let focus = Self.focusedWidget else { return }
                    Self.focusedWidget = nil
                    expanded = focus
                    // Bring the opened widget into view once it has laid out.
                    DispatchQueue.main.async { proxy.scrollTo(focus, anchor: .top) }
                }
            }
        }
    }
}

private struct WidgetSettingsRow: View {
    let kind: WidgetKind
    @Binding var expanded: String?
    private var store: HUDStore { .shared }

    var body: some View {
        let context = store.makeContext(for: kind, placement: .app)
        DisclosureGroup(isExpanded: Binding(get: { expanded == kind.id },
                                            set: { expanded = $0 ? kind.id : nil })) {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(kind.info.features) { feature in
                        Toggle(feature.title, isOn: Binding(get: { context.isOn(feature.id) },
                                                            set: { context.set(feature.id, on: $0) }))
                    }
                    if let settings = kind.makeSettings {
                        settings(context).padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                kind.makeContent(context)
                    .frame(width: kind.info.width)
                    .environment(\.hudChrome, .standalone)
            }
            .padding(.vertical, 6)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: kind.info.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 22)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(kind.info.title)
                    Text(kind.info.summary).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Show \(kind.info.title)", isOn: Binding(get: { store.isEnabled(kind.id) },
                                                                set: { store.setEnabled(kind.id, $0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
    }
}
