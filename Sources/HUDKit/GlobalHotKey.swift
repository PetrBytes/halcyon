import AppKit
import Carbon.HIToolbox
import Observation

/// A keyboard shortcut: a virtual key code plus Carbon modifier flags.
public struct KeyCombo: Codable, Hashable, Sendable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32
    /// How the shortcut is shown, e.g. "⌥`".
    public var display: String

    public init(keyCode: UInt32, carbonModifiers: UInt32, display: String) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.display = display
    }

    /// Option + the key left of 1 (` on US keyboards).
    public static let defaultToggle = KeyCombo(keyCode: UInt32(kVK_ANSI_Grave),
                                               carbonModifiers: UInt32(optionKey), display: "⌥`")

    /// A shortcut from a key press, or nil if it needs a modifier and has none
    /// (function keys work alone; everything else needs ⌘, ⌥ or ⌃).
    public init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var carbon: UInt32 = 0
        var symbols = ""
        if flags.contains(.control) { carbon |= UInt32(controlKey); symbols += "⌃" }
        if flags.contains(.option) { carbon |= UInt32(optionKey); symbols += "⌥" }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey); symbols += "⇧" }
        if flags.contains(.command) { carbon |= UInt32(cmdKey); symbols += "⌘" }
        let code = Int(event.keyCode)
        let functionKey = Self.functionKeys[code]
        guard functionKey != nil || flags.contains(.command) || flags.contains(.option) || flags.contains(.control)
        else { return nil }
        let name = functionKey ?? Self.specialKeys[code]
            ?? event.charactersIgnoringModifiers?.uppercased().trimmingCharacters(in: .whitespaces) ?? "?"
        self.init(keyCode: UInt32(code), carbonModifiers: carbon, display: symbols + (name.isEmpty ? "?" : name))
    }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    private static let specialKeys: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_DownArrow: "↓", kVK_UpArrow: "↑",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_ForwardDelete: "⌦",
    ]
}

/// One system-wide shortcut through Carbon's RegisterEventHotKey, which needs no Accessibility
/// permission and reports key release as well as press (for hold-to-peek).
@MainActor @Observable
public final class GlobalHotKey {
    public static let shared = GlobalHotKey()

    /// The shortcut macOS refused to register (usually because another app already uses it),
    /// so settings can say so. Nil while the shortcut works or none is set.
    public private(set) var refusedCombo: KeyCombo?

    @ObservationIgnored public var onPress: (() -> Void)?
    @ObservationIgnored public var onRelease: (() -> Void)?

    @ObservationIgnored private var hotKeyRef: EventHotKeyRef?
    @ObservationIgnored private var handlerRef: EventHandlerRef?
    @ObservationIgnored private var combo: KeyCombo?
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var reportedRefusal: KeyCombo?

    /// Registers `combo` (replacing the previous one), or removes the shortcut when nil.
    /// Returns false if macOS refused it, usually because another app already uses it.
    @discardableResult
    public func register(_ combo: KeyCombo?) -> Bool {
        guard combo != self.combo || hotKeyRef == nil else { return true }
        self.combo = combo
        return apply()
    }

    /// Lets a shortcut recorder see the current shortcut as a normal key press.
    public func suspend() {
        suspended = true
        _ = apply()
    }

    public func resume() {
        suspended = false
        _ = apply()
    }

    private func apply() -> Bool {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        guard let combo, !suspended else {
            if self.combo == nil { report(nil) }
            return true
        }
        installHandler()
        let id = EventHotKeyID(signature: OSType(0x4841_4C43), id: 1)   // 'HALC'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, id,
                                         GetApplicationEventTarget(), 0, &ref)
        hotKeyRef = status == noErr ? ref : nil
        report(status == noErr ? nil : combo)
        return status == noErr
    }

    /// Publishes a refusal only when it changes. It never reads `refusedCombo`, because this runs
    /// inside the HUD's settings observation, which must not start tracking it.
    private func report(_ refused: KeyCombo?) {
        guard refused != reportedRefusal else { return }
        reportedRefusal = refused
        refusedCombo = refused
    }

    private func installHandler() {
        guard handlerRef == nil else { return }
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            // Carbon delivers hot key events on the main thread.
            MainActor.assumeIsolated {
                if pressed { GlobalHotKey.shared.onPress?() } else { GlobalHotKey.shared.onRelease?() }
            }
            return noErr
        }, 2, &types, nil, &handlerRef)
    }
}
