import ApplicationServices
import HUDKit
import SwiftUI

/// Settings › Clipboard.
struct ClipboardPane: View {
    @AppStorage(ClipboardHistory.Keys.enabled) private var enabled = false
    @AppStorage(ClipboardHistory.Keys.shortcutEnabled) private var shortcutEnabled = true
    @AppStorage(ClipboardHistory.Keys.shortcut) private var shortcutData = Data()
    @AppStorage(ClipboardHistory.Keys.limit) private var limit = 50
    @AppStorage(ClipboardHistory.Keys.remember) private var remember = true
    @AppStorage(ClipboardHistory.Keys.pasteDirectly) private var pasteDirectly = true
    @State private var canPaste = AXIsProcessTrusted()
    @State private var confirmClear = false

    private var history: ClipboardHistory { .shared }

    var body: some View {
        SettingsPage(title: "Clipboard",
                     subtitle: "Halcyon remembers what you copy. Press the shortcut in any app to paste something from earlier.") {
            SettingsCard {
                SettingsRow(symbol: "doc.on.clipboard", title: "Keep a clipboard history",
                            subtitle: "Text only. Copies that apps mark as secret, like passwords from a password manager, are skipped.") {
                    RowSwitch(title: "Keep a clipboard history", isOn: $enabled)
                }
            }

            SettingsCard(title: "Shortcut") {
                SettingsRow(symbol: "keyboard", title: "Open the clipboard menu from any app") {
                    RowSwitch(title: "Clipboard shortcut", isOn: $shortcutEnabled)
                }
                SettingsDivider()
                SettingsRow(symbol: "command", title: "Shortcut",
                            subtitle: "⌃V by default. ⌘V still pastes as usual. If ⌃V matters in an app you use (Terminal, Vim), pick another, like ⇧⌘V.") {
                    HotKeyRecorder(combo: Binding(get: { ClipboardHistory.decode(shortcutData) },
                                                  set: { shortcutData = ClipboardHistory.encode($0) }))
                }
                .disabled(!shortcutEnabled)
                if enabled, shortcutEnabled, let refused = history.hotKey.refusedCombo {
                    RowNote(text: "macOS refused \(refused.display). Another app probably uses it: pick another.",
                            tint: Palette.warning, symbol: "exclamationmark.triangle")
                }
            }
            .disabled(!enabled)

            SettingsCard(title: "Pasting") {
                SettingsRow(symbol: "arrow.down.doc", title: "Paste right away",
                            subtitle: "Off: picking an item only copies it, and you press ⌘V yourself.") {
                    RowSwitch(title: "Paste right away", isOn: $pasteDirectly)
                }
                if pasteDirectly {
                    SettingsDivider()
                    SettingsRow(symbol: canPaste ? "checkmark.shield" : "hand.raised",
                                title: canPaste ? "Halcyon may paste for you" : "Allow Halcyon to paste for you",
                                subtitle: canPaste
                                    ? "Allowed in System Settings › Privacy & Security › Accessibility."
                                    : "macOS asks you to turn Halcyon on under Privacy & Security › Accessibility. Halcyon only uses it to press ⌘V and to open the menu at your text cursor.",
                                tint: canPaste ? Palette.good : Palette.warning) {
                        if !canPaste {
                            Button("Allow…") { ClipboardPanel.requestPastePermission() }
                        }
                    }
                }
            }
            .disabled(!enabled)

            SettingsCard(title: "History",
                         footer: "The history stays on this Mac, in Application Support/Halcyon, readable only by your user account. Nothing is uploaded.") {
                SettingsRow(symbol: "number", title: "Keep the last",
                            subtitle: "Pinned items are kept on top of these and never dropped.") {
                    Picker("Items", selection: $limit) {
                        ForEach(ClipboardHistory.limits, id: \.self) { Text("\($0) items").tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsDivider()
                SettingsRow(symbol: "externaldrive", title: "Remember after Halcyon quits",
                            subtitle: "Off: the history is forgotten when Halcyon quits or the Mac restarts.") {
                    RowSwitch(title: "Remember after Halcyon quits", isOn: $remember)
                }
                SettingsDivider()
                SettingsRow(symbol: "trash", title: "Clear the history",
                            subtitle: "\(history.items.count) item\(history.items.count == 1 ? "" : "s") now, \(history.items.filter(\.pinned).count) pinned.",
                            tint: Palette.critical) {
                    Button("Clear…") { confirmClear = true }
                        .disabled(history.items.isEmpty)
                }
            }
            .confirmationDialog("Clear the clipboard history?", isPresented: $confirmClear) {
                Button("Clear All but Pinned", role: .destructive) { history.clear() }
                Button("Clear Everything", role: .destructive) { history.clear(includingPinned: true) }
            } message: {
                Text("This can't be undone. What's on the clipboard right now stays there.")
            }

            if enabled && !history.items.isEmpty {
                SettingsCard(title: "Recent") {
                    ForEach(Array(history.items.prefix(8).enumerated()), id: \.element.id) { index, item in
                        if index > 0 { SettingsDivider() }
                        RecentClipRow(item: item)
                    }
                }
            }
        }
        // Coming back from System Settings: show the new permission state.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            canPaste = AXIsProcessTrusted()
        }
    }
}

private struct RecentClipRow: View {
    let item: ClipItem

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: item.pinned ? "pin.fill" : "text.alignleft", tint: item.pinned ? Palette.warning : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.preview(limit: 90)).lineLimit(1)
                HStack(spacing: 6) {
                    if let app = item.app { Text(app) }
                    Text(item.date, format: .relative(presentation: .named))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button {
                ClipboardHistory.shared.togglePin(item)
            } label: {
                Image(systemName: item.pinned ? "pin.slash" : "pin")
            }
            .buttonStyle(.borderless)
            .help(item.pinned ? "Unpin" : "Pin: keep it on top and never drop it")
            Button {
                ClipboardHistory.shared.copy(item)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy")
            Button {
                ClipboardHistory.shared.remove(item)
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Remove from the history")
        }
        .padding(.vertical, 6)
    }
}

/// The clipboard history as a HUD widget: the last few copies.
struct ClipboardWidget: HUDWidget {
    static let info = WidgetInfo(
        id: "halcyon.clipboard", title: "Clipboard", symbol: "doc.on.clipboard",
        summary: "Your last few copies. Turn on the history in Settings › Clipboard.",
        features: [WidgetFeature("apps", "Show which app each came from"),
                   WidgetFeature("more", "Show eight instead of four", on: false)],
        width: 280, defaultPosition: HUDPosition(x: 1, y: 0.62))

    @MainActor static func content(_ context: WidgetContext) -> some View {
        ClipboardWidgetView(context: context)
    }
}

private struct ClipboardWidgetView: View {
    let context: WidgetContext
    private var history: ClipboardHistory { .shared }

    var body: some View {
        HUDCard("Clipboard", symbol: "doc.on.clipboard") {
            if !ClipboardHistory.isEnabled {
                HUDPlaceholder(symbol: "doc.on.clipboard", title: "History is off",
                               message: "Turn it on in Settings › Clipboard.",
                               actionTitle: "Open Settings", action: { context.openSettings() })
            } else if history.items.isEmpty {
                Text("Nothing copied yet").foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(history.items.prefix(context.isOn("more") ? 8 : 4)) { item in
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                if item.pinned {
                                    Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Palette.warning)
                                }
                                Text(item.preview(limit: 80)).lineLimit(1)
                            }
                            if context.isOn("apps"), let app = item.app {
                                Text(app).font(.system(size: 10)).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
        } accessory: {
            if ClipboardHistory.isEnabled {
                Text(ClipboardHistory.shortcut.display)
            }
        }
    }
}
