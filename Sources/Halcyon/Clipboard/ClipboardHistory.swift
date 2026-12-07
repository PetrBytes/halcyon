import AppKit
import Carbon.HIToolbox
import HUDKit
import Observation

/// Something that was copied. Text only: images and files are left to the system clipboard.
struct ClipItem: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var text: String
    var date: Date
    /// The app that was in front when it was copied.
    var app: String?
    var pinned = false

    /// One line for lists: whitespace squeezed, cut to `limit` characters.
    func preview(limit: Int = 140) -> String {
        let squeezed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return squeezed.count > limit ? String(squeezed.prefix(limit)) + "…" : squeezed
    }
}

/// Halcyon's clipboard history: remembers what you copy, so a shortcut (⌃V unless changed)
/// can bring any of it back.
///
/// macOS has no "clipboard changed" notification, so while the history is on Halcyon checks
/// the clipboard's change counter twice a second, which costs next to nothing. It skips
/// anything an app marks as secret or temporary (password managers do), and keeps text only.
/// Everything stays on this Mac, in Application Support, readable only by you.
@MainActor @Observable
final class ClipboardHistory {
    static let shared = ClipboardHistory()

    /// Newest first. Pinned items are kept when the history is cleared or trimmed.
    private(set) var items: [ClipItem] = []
    /// The global shortcut that opens the clipboard menu.
    let hotKey: GlobalHotKey

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastChangeCount = -1
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var loaded = false

    private init() {
        hotKey = GlobalHotKey(id: 3)   // 1 is the widget HUD's, 2 Keep Awake's
    }

    // MARK: Settings

    enum Keys {
        /// Bool, default off: keep a history at all.
        static let enabled = "clipboard.enabled"
        /// Bool, default on: the shortcut opens the clipboard menu.
        static let shortcutEnabled = "clipboard.shortcutEnabled"
        /// Data, a JSON KeyCombo. Default ⌃V.
        static let shortcut = "clipboard.shortcut"
        /// Int, how many items to keep (pinned ones don't count). Default 50.
        static let limit = "clipboard.limit"
        /// Bool, default on: keep the history when Halcyon quits.
        static let remember = "clipboard.remember"
        /// Bool, default on: picking an item pastes it (needs Accessibility), not just copies it.
        static let pasteDirectly = "clipboard.pasteDirectly"
    }

    static let limits = [20, 50, 100, 200]

    /// ⌃V, as on Windows' clipboard history (⊞V) but with the key a Mac leaves free.
    static let defaultShortcut = KeyCombo(keyCode: UInt32(kVK_ANSI_V), carbonModifiers: UInt32(controlKey),
                                          display: "⌃V")

    static var isEnabled: Bool { bool(Keys.enabled, default: false) }
    static var shortcutEnabled: Bool { bool(Keys.shortcutEnabled, default: true) }
    static var remember: Bool { bool(Keys.remember, default: true) }
    static var pasteDirectly: Bool { bool(Keys.pasteDirectly, default: true) }
    static var limit: Int { UserDefaults.standard.object(forKey: Keys.limit) as? Int ?? 50 }
    static var shortcut: KeyCombo { decode(UserDefaults.standard.data(forKey: Keys.shortcut)) }

    static func decode(_ data: Data?) -> KeyCombo {
        guard let data, !data.isEmpty, let combo = try? JSONDecoder().decode(KeyCombo.self, from: data)
        else { return defaultShortcut }
        return combo
    }

    static func encode(_ combo: KeyCombo) -> Data { (try? JSONEncoder().encode(combo)) ?? Data() }

    private static func bool(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? value
    }

    // MARK: Control

    /// Once at launch.
    func setUp() {
        hotKey.onPress = { ClipboardPanel.shared.toggle() }
        applySettings()
    }

    /// Re-reads the settings. Cheap enough to run on every preferences change.
    func applySettings() {
        let on = Self.isEnabled
        hotKey.register(on && Self.shortcutEnabled ? Self.shortcut : nil)
        if on {
            loadIfNeeded()
            startWatching()
        } else {
            stopWatching()
        }
        if !Self.remember { deleteSavedHistory() }
        trim()
    }

    private func startWatching() {
        guard timer == nil else { return }
        lastChangeCount = NSPasteboard.general.changeCount   // what's there now isn't new
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { ClipboardHistory.shared.check() }
        }
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopWatching() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: Reading the clipboard

    /// Pasteboard types apps use to say "don't keep this" (see nspasteboard.org).
    private static let skippedTypes: Set<String> = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword",
        "de.petermaurer.TransientPasteboardType", "com.typeit4me.clipping",
        "Pasteboard generator type", "net.antelle.keeweb",
    ]

    /// Longer text is left out of the history (it stays on the clipboard as usual).
    private static let maxLength = 200_000

    private func check() {
        let pasteboard = NSPasteboard.general
        let count = pasteboard.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count
        let types = Set((pasteboard.types ?? []).map(\.rawValue))
        guard types.isDisjoint(with: Self.skippedTypes),
              let text = pasteboard.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.count <= Self.maxLength
        else { return }
        add(text, app: NSWorkspace.shared.frontmostApplication?.localizedName)
    }

    private func add(_ text: String, app: String?) {
        var item = ClipItem(text: text, date: Date(), app: app)
        if let i = items.firstIndex(where: { $0.text == text }) {
            item.pinned = items[i].pinned
            item.id = items[i].id
            items.remove(at: i)
        }
        items.insert(item, at: 0)
        trim()
        scheduleSave()
    }

    // MARK: Using items

    /// Puts an item back on the clipboard and moves it to the top of the history.
    func copy(_ item: ClipItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(item.text, forType: .string)
        lastChangeCount = pasteboard.changeCount   // our own write isn't a new copy
        if let i = items.firstIndex(where: { $0.id == item.id }) {
            var moved = items.remove(at: i)
            moved.date = Date()
            items.insert(moved, at: 0)
            scheduleSave()
        }
    }

    func togglePin(_ item: ClipItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[i].pinned.toggle()
        scheduleSave()
    }

    func remove(_ item: ClipItem) {
        items.removeAll { $0.id == item.id }
        scheduleSave()
    }

    /// Forgets everything but the pinned items, or everything with `includingPinned`.
    func clear(includingPinned: Bool = false) {
        items.removeAll { includingPinned || !$0.pinned }
        scheduleSave()
    }

    private func trim() {
        let limit = Self.limit
        var unpinned = 0
        let kept = items.filter { item in
            if item.pinned { return true }
            unpinned += 1
            return unpinned <= limit
        }
        if kept.count != items.count { items = kept }
    }

    // MARK: Saving

    private static var fileURL: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Halcyon", isDirectory: true)
        return folder.appendingPathComponent("clipboard.json")
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard Self.remember, let data = try? Data(contentsOf: Self.fileURL),
              let saved = try? JSONDecoder().decode([ClipItem].self, from: data) else { return }
        // Anything copied since launch stays on top.
        let known = Set(items.map(\.text))
        items += saved.filter { !known.contains($0.text) }
        trim()
    }

    private func scheduleSave() {
        guard Self.remember else { return }
        saveTask?.cancel()
        let snapshot = items
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            Self.write(snapshot)
        }
    }

    private static func write(_ items: [ClipItem]) {
        let url = fileURL
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: url, options: [.atomic])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func deleteSavedHistory() {
        saveTask?.cancel()
        try? FileManager.default.removeItem(at: Self.fileURL)
    }
}
