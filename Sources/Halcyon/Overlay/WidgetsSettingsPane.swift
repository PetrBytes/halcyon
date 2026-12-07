import HUDKit
import SwiftUI

/// Settings › Widgets: the HUD shortcut and look, arranging widgets on screen (edit mode is only
/// reachable from here, in the app window), and each widget's on/off switch, feature toggles,
/// own settings and a live preview.
struct WidgetsSettingsPane: View {
    /// Set before opening the pane to expand one widget (a widget's "Set up" button).
    static var focusedWidget: String?

    @Bindable private var store = HUDStore.shared
    private var hud: HUDController { .shared }
    @State private var expanded: String?

    var body: some View {
        Form {
            Section {
                Toggle("Widget HUD", isOn: $store.settings.isEnabled)
                LabeledContent("Shortcut") {
                    HotKeyRecorder(combo: $store.settings.hotKey)
                }
                if store.settings.isEnabled, let refused = GlobalHotKey.shared.refusedCombo,
                   refused == store.settings.hotKey {
                    Label("macOS didn't accept \(refused.display). Another app probably uses it, so pick a different shortcut.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                Picker("When pressed", selection: $store.settings.activation) {
                    Text("Show or hide the widgets").tag(HUDSettings.Activation.toggle)
                    Text("Show the widgets while held").tag(HUDSettings.Activation.hold)
                }
                Toggle("Show widgets when Halcyon opens", isOn: $store.settings.showAtLaunch)
                HStack {
                    Button(hud.isEditing ? "Done Arranging" : "Arrange Widgets on Screen…") {
                        hud.isEditing ? hud.endEditing() : hud.beginEditing()
                    }
                    .buttonStyle(.borderedProminent)
                    Button(hud.isVisible ? "Hide Widgets" : "Show Widgets") { hud.toggle() }
                        .disabled(hud.isEditing || !store.settings.isEnabled)
                    Spacer()
                }
            } header: {
                Text("Widget HUD")
            } footer: {
                Text("Widgets float above every app, even full-screen ones, and clicks go straight through them. Arranging only happens from here: drag the widgets on screen, then press Done or Esc.")
            }

            Section("Look") {
                LabeledContent("Opacity") {
                    Slider(value: $store.settings.opacity, in: 0.3...1)
                        .frame(maxWidth: 220)
                }
                Toggle("Fade when the pointer comes near", isOn: $store.settings.fadeNearCursor)
                if store.settings.fadeNearCursor {
                    LabeledContent("Fade starts") {
                        HStack {
                            Slider(value: $store.settings.fadeDistance, in: 30...260)
                                .frame(maxWidth: 220)
                            Text("\(Int(store.settings.fadeDistance)) pt").monospacedDigit()
                                .foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                        }
                    }
                }
                Picker("Appearance", selection: $store.settings.appearance) {
                    Text("Dark glass").tag(HUDSettings.Appearance.dark)
                    Text("Light glass").tag(HUDSettings.Appearance.light)
                    Text("Match the system").tag(HUDSettings.Appearance.system)
                }
                Picker("Show on", selection: $store.settings.display) {
                    Text("The display with the pointer").tag(HUDSettings.Display.withCursor)
                    Text("The main display").tag(HUDSettings.Display.main)
                }
                Toggle("Hide widgets from screenshots and screen sharing", isOn: $store.settings.hideFromScreenCapture)
            }

            Section {
                ForEach(WidgetRegistry.shared.kinds) { kind in
                    WidgetSettingsRow(kind: kind, expanded: $expanded)
                }
            } header: {
                Text("Widgets")
            } footer: {
                Text("A widget only reads data while it is on screen, so hidden widgets cost nothing.")
            }
        }
        .formStyle(.grouped)
        .seeThroughUnderBrand()
        .navigationTitle("Widgets")
        .onAppear {
            if let focus = Self.focusedWidget { expanded = focus }
            Self.focusedWidget = nil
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
