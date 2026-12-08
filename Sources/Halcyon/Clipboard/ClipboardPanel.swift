import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Observation
import HUDKit
import SwiftUI

/// What the clipboard menu shows: the search text and which row is selected.
@MainActor @Observable
final class ClipboardPanelState {
    var query = "" {
        didSet { selection = 0 }
    }
    var selection = 0
    /// Shown at the bottom, e.g. after copying without permission to paste.
    var notice: String?

    /// The history filtered by the search text, pinned items first.
    var results: [ClipItem] {
        let all = ClipboardHistory.shared.items
        let sorted = all.filter(\.pinned) + all.filter { !$0.pinned }
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return sorted }
        return sorted.filter { item in
            let text = item.text.lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    var selected: ClipItem? {
        let list = results
        return list.indices.contains(selection) ? list[selection] : nil
    }
}

/// The clipboard menu: a small floating list of recent copies that opens at the text cursor
/// (or the pointer). Type to search, ↑↓ to choose, ↩ to paste, ⌘1–⌘9 for the first nine.
@MainActor
final class ClipboardPanel {
    static let shared = ClipboardPanel()

    let state = ClipboardPanelState()
    private var panel: FloatingPanel?
    private var keyMonitor: Any?

    var isOpen: Bool { panel?.isVisible == true }

    func toggle() {
        if isOpen { close() } else { open() }
    }

    func open() {
        guard ClipboardHistory.isEnabled else {
            AppDelegate.show(.clipboard)
            return
        }
        state.query = ""
        state.selection = 0
        state.notice = nil
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.fitToContent()
        panel.place(near: Self.anchorPoint())
        panel.present()
        installKeyMonitor()
    }

    func close() {
        removeKeyMonitor()
        panel?.orderOut(nil)
    }

    private func makePanel() -> FloatingPanel {
        let panel = FloatingPanel(rootView: AnyView(ClipboardPanelView(state: state).themed(background: false)))
        panel.onResignKey = { [weak self] in self?.close() }
        return panel
    }

    // MARK: Choosing

    /// Copies the item and, if allowed, pastes it into the app in front.
    func choose(_ item: ClipItem) {
        ClipboardHistory.shared.copy(item)
        guard ClipboardHistory.pasteDirectly else {
            close()
            return
        }
        guard AXIsProcessTrusted() else {
            // Without Accessibility Halcyon can't press ⌘V for you: say so and stay open.
            state.notice = "Copied. Press ⌘V to paste, or allow Halcyon to paste for you."
            return
        }
        close()
        // Let the app underneath take the keyboard back before the paste arrives.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { Self.pressCommandV() }
    }

    /// Asks macOS to let Halcyon press keys (System Settings › Privacy & Security › Accessibility).
    static func requestPastePermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private static func pressCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let key = CGKeyCode(kVK_ANSI_V)
        let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    // MARK: Keyboard

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { ClipboardPanel.shared.handle(event) ? nil : event }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// True if the key was used here; false lets it reach the search field.
    private func handle(_ event: NSEvent) -> Bool {
        guard isOpen, event.window === panel else { return false }
        let results = state.results
        let command = event.modifierFlags.contains(.command)
        switch Int(event.keyCode) {
        case kVK_Escape:
            close()
        case kVK_DownArrow:
            if !results.isEmpty { state.selection = min(state.selection + 1, results.count - 1) }
        case kVK_UpArrow:
            state.selection = max(state.selection - 1, 0)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if let item = state.selected { choose(item) }
        case kVK_Delete where command:
            if let item = state.selected { ClipboardHistory.shared.remove(item) }
        case kVK_ANSI_P where command:
            if let item = state.selected { ClipboardHistory.shared.togglePin(item) }
        default:
            // ⌘1–⌘9 pick a row directly.
            if command, let digit = Self.digitKeys.firstIndex(of: Int(event.keyCode)), digit < results.count {
                choose(results[digit])
                return true
            }
            return false
        }
        return true
    }

    private static let digitKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                                    kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    // MARK: Where to open

    /// The text cursor in the app in front, if Accessibility allows asking; else the pointer.
    private static func anchorPoint() -> CGPoint {
        if let caret = caretRect() {
            // Accessibility uses a top-left origin on the main screen; AppKit a bottom-left one.
            let mainHeight = NSScreen.screens.first?.frame.height ?? 0
            return CGPoint(x: caret.minX, y: mainHeight - caret.maxY)
        }
        return NSEvent.mouseLocation
    }

    private static func caretRect() -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        var range: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success,
              let range else { return nil }
        var bounds: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                         range, &bounds) == .success,
              let bounds, CFGetTypeID(bounds) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(bounds as! AXValue, .cgRect, &rect), rect.width >= 0, rect.height > 0 else { return nil }
        return rect
    }
}

/// The clipboard menu's content.
struct ClipboardPanelView: View {
    @Bindable var state: ClipboardPanelState
    @FocusState private var searchFocused: Bool

    var body: some View {
        let results = state.results
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search your clipboard", text: $state.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($searchFocused)
                Text(ClipboardHistory.shortcut.display)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()
            if results.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard").font(.system(size: 22)).foregroundStyle(.secondary)
                    Text(state.query.isEmpty ? "Nothing copied yet" : "No matches")
                        .font(.system(size: 13, weight: .medium))
                    if state.query.isEmpty {
                        Text("Copy some text and it shows up here.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                                ClipRow(item: item, index: index, isSelected: index == state.selection)
                                    .id(item.id)
                                    .onTapGesture { ClipboardPanel.shared.choose(item) }
                                    .onHover { inside in if inside { state.selection = index } }
                            }
                        }
                        .padding(6)
                    }
                    .frame(height: min(CGFloat(results.count) * 44 + 12, 340))
                    .onChange(of: state.selection) { _, new in
                        if results.indices.contains(new) { proxy.scrollTo(results[new].id) }
                    }
                }
            }
            Divider()
            footer
        }
        .frame(width: 400)
        .onAppear { searchFocused = true }
    }

    @ViewBuilder private var footer: some View {
        if let notice = state.notice {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.good)
                Text(notice).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("Allow…") { ClipboardPanel.requestPastePermission() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        } else {
            HStack(spacing: 12) {
                hint("↩", "Paste")
                hint("⌘P", "Pin")
                hint("⌘⌫", "Remove")
                Spacer()
                Button {
                    ClipboardPanel.shared.close()
                    AppDelegate.show(.clipboard)
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Clipboard settings")
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
        }
    }

    private func hint(_ keys: String, _ title: String) -> some View {
        HStack(spacing: 4) {
            Text(keys).font(.system(size: 11, weight: .semibold))
            Text(title).font(.system(size: 11))
        }
        .foregroundStyle(.secondary)
    }
}

private struct ClipRow: View {
    let item: ClipItem
    let index: Int
    let isSelected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: item.pinned ? "pin.fill" : "text.alignleft")
                .font(.system(size: 11))
                .foregroundStyle(item.pinned ? Palette.warning : Color.secondary)
                .frame(width: 14)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.preview())
                    .font(.system(size: 13))
                    .lineLimit(2)
                    .truncationMode(.tail)
                HStack(spacing: 6) {
                    if let app = item.app { Text(app) }
                    Text(item.date, format: .relative(presentation: .named))
                }
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            if index < 9 {
                Text("⌘\(index + 1)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.clear))
        .contentShape(Rectangle())
    }
}
