import CoreGraphics
import Foundation
import Observation

/// One display's brightness. `level` is nil when macOS can't tell (most third-party monitors,
/// which only take brightness over DDC).
public struct DisplayLevel: Identifiable, Equatable, Sendable {
    public let id: CGDirectDisplayID
    public let isBuiltIn: Bool
    /// 0...1
    public let level: Double?

    public init(id: CGDirectDisplayID, isBuiltIn: Bool, level: Double?) {
        self.id = id; self.isBuiltIn = isBuiltIn; self.level = level
    }
}

/// Display brightness and the keyboard light, read once a heartbeat while something shows them,
/// and set on request. Uses the same private system frameworks as the brightness keys
/// (DisplayServices, CoreBrightness), loaded on first use; where they are missing, the levels
/// read as nil and the setters do nothing.
@MainActor @Observable
public final class DisplayMonitor: Monitor {
    public static let shared = DisplayMonitor()
    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(1))

    public private(set) var displays: [DisplayLevel] = []
    /// 0...1; nil without a backlit keyboard.
    public private(set) var keyboard: Double?
    public private(set) var hasRead = false

    /// Made-up readings for CI screenshots (`HALCYON_DEBUG_DEMO_METRICS`): the runner has no
    /// built-in display or keyboard.
    @ObservationIgnored public var demo = false
    /// A value set by the user wins over reads for a moment, so a slider doesn't jump back.
    @ObservationIgnored private var heldUntil: UInt64 = 0

    private init() {
        schedule.onTick = { [weak self] in await self?.refresh() }
    }

    private func refresh() async {
        guard monotonicNanoseconds() >= heldUntil else { return }
        let fresh: ([DisplayLevel], Double?)
        if demo {
            fresh = ([DisplayLevel(id: CGMainDisplayID(), isBuiltIn: true, level: 0.62)], 0.35)
        } else {
            fresh = await MetricsQueue.run { (BrightnessControl.shared.displays(), BrightnessControl.shared.keyboardLevel()) }
        }
        // Rounded to whole percent: nobody sees less, and it spares redraws.
        let displays = fresh.0.map { DisplayLevel(id: $0.id, isBuiltIn: $0.isBuiltIn, level: $0.level.map(Self.rounded)) }
        let keyboard = fresh.1.map(Self.rounded)
        if displays != self.displays { self.displays = displays }
        if keyboard != self.keyboard { self.keyboard = keyboard }
        if !hasRead { hasRead = true }
    }

    public func setBrightness(_ level: Double, display id: CGDirectDisplayID) {
        let value = Swift.min(1, Swift.max(0, level))
        displays = displays.map { $0.id == id ? DisplayLevel(id: id, isBuiltIn: $0.isBuiltIn, level: value) : $0 }
        hold()
        guard !demo else { return }
        MetricsQueue.queue.async { BrightnessControl.shared.setBrightness(Float(value), display: id) }
    }

    public func setKeyboard(_ level: Double) {
        let value = Swift.min(1, Swift.max(0, level))
        keyboard = value
        hold()
        guard !demo else { return }
        MetricsQueue.queue.async { BrightnessControl.shared.setKeyboardLevel(Float(value)) }
    }

    private func hold() { heldUntil = monotonicNanoseconds() + 1_500_000_000 }

    private static func rounded(_ v: Double) -> Double { (Swift.min(1, Swift.max(0, v)) * 100).rounded() / 100 }
}

/// The private calls behind the brightness keys. Only used on `MetricsQueue`.
final class BrightnessControl: @unchecked Sendable {
    static let shared = BrightnessControl()

    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias KeyboardGet = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias KeyboardSet = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
    private typealias KeyboardIDs = @convention(c) (AnyObject, Selector) -> NSArray?
    private typealias KeyboardBuiltIn = @convention(c) (AnyObject, Selector, UInt64) -> Bool

    private lazy var displayServices: UnsafeMutableRawPointer? =
        dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private lazy var getBrightness: GetBrightness? = displayServices
        .flatMap { dlsym($0, "DisplayServicesGetBrightness") }
        .map { unsafeBitCast($0, to: GetBrightness.self) }
    private lazy var setBrightnessFn: SetBrightness? = displayServices
        .flatMap { dlsym($0, "DisplayServicesSetBrightness") }
        .map { unsafeBitCast($0, to: SetBrightness.self) }

    private lazy var keyboardClient: NSObject? = {
        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        return (NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type)?.init()
    }()
    /// The built-in keyboard's backlight id; nil without one.
    private lazy var keyboardID: UInt64? = {
        guard let client = keyboardClient else { return nil }
        let idsSel = NSSelectorFromString("copyKeyboardBacklightIDs")
        guard client.responds(to: idsSel) else { return nil }
        let ids = unsafeBitCast(client.method(for: idsSel), to: KeyboardIDs.self)(client, idsSel) as? [NSNumber] ?? []
        let builtInSel = NSSelectorFromString("isKeyboardBuiltIn:")
        if client.responds(to: builtInSel) {
            let isBuiltIn = unsafeBitCast(client.method(for: builtInSel), to: KeyboardBuiltIn.self)
            if let id = ids.first(where: { isBuiltIn(client, builtInSel, $0.uint64Value) }) { return id.uint64Value }
        }
        return ids.first?.uint64Value
    }()

    func displays() -> [DisplayLevel] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).filter { CGDisplayIsActive($0) != 0 && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
            .map { id in
                var value: Float = 0
                let level = getBrightness.flatMap { $0(id, &value) == 0 ? Double(value) : nil }
                return DisplayLevel(id: id, isBuiltIn: CGDisplayIsBuiltin(id) != 0, level: level)
            }
            .sorted { $0.isBuiltIn && !$1.isBuiltIn }
    }

    func setBrightness(_ value: Float, display: CGDirectDisplayID) {
        _ = setBrightnessFn?(display, value)
    }

    func keyboardLevel() -> Double? {
        guard let client = keyboardClient, let id = keyboardID else { return nil }
        let sel = NSSelectorFromString("brightnessForKeyboard:")
        guard client.responds(to: sel) else { return nil }
        let value = unsafeBitCast(client.method(for: sel), to: KeyboardGet.self)(client, sel, id)
        return value.isFinite ? Double(value) : nil
    }

    func setKeyboardLevel(_ value: Float) {
        guard let client = keyboardClient, let id = keyboardID else { return }
        let sel = NSSelectorFromString("setBrightness:forKeyboard:")
        guard client.responds(to: sel) else { return }
        _ = unsafeBitCast(client.method(for: sel), to: KeyboardSet.self)(client, sel, value, id)
    }
}
