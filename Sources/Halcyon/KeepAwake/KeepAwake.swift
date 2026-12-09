import AppKit
import Carbon.HIToolbox
import FanControlCore
import HUDKit
import IOKit.ps
import IOKit.pwr_mgt
import Observation

/// Keep Awake: stops the Mac from going to sleep on its own, for a while or until it's turned
/// off, and can keep the display on as well.
///
/// It holds an IOKit power assertion, the mechanism the `caffeinate` command uses. That needs
/// no permission, and macOS drops the assertion by itself when Halcyon quits or crashes, so a
/// Mac is never left unable to sleep. Closing the lid or choosing Sleep still sleeps the Mac,
/// unless "with the lid closed" is on: then Halcyon's root helper turns system sleep off for a
/// 90 s lease that this renews every 30 s, so a quit or crash lets the Mac sleep again soon.
///
/// Keeping the display on also tells macOS the user is active every 30 s. The display assertion
/// alone stops the screen from sleeping, but not the screen saver or the lock that follows it,
/// so the screen still went dark or locked while Keep Awake was on.
///
/// Costs nothing while off. While on there is one timer for the end time, with the display on
/// a 30 s activity tick, and, if the low battery stop is on, a battery check once a minute.
@MainActor @Observable
final class KeepAwake {
    static let shared = KeepAwake()

    /// Keeping the Mac awake right now.
    private(set) var isActive = false
    /// When it turns itself off; nil while it lasts until turned off.
    private(set) var endsAt: Date?
    /// The length of the current session in minutes (0: until turned off).
    private(set) var sessionMinutes = 0
    /// Why it last turned itself off early, e.g. low battery. Cleared by the next start.
    private(set) var stopNote: String?
    /// Set while "with the lid closed" is wanted but the helper couldn't hold it.
    private(set) var lidNote: String?

    /// The global shortcut that turns it on and off (Settings › Keep Awake).
    let hotKey: GlobalHotKey

    @ObservationIgnored private var systemAssertion: IOPMAssertionID?
    @ObservationIgnored private var displayAssertion: IOPMAssertionID?
    @ObservationIgnored private var endTimer: Timer?
    @ObservationIgnored private var batteryTimer: Timer?
    @ObservationIgnored private var activityTimer: Timer?
    @ObservationIgnored private var activityAssertion = IOPMAssertionID(0)
    @ObservationIgnored private var lidTimer: Timer?
    /// The helper was last asked to keep the Mac awake with the lid closed.
    @ObservationIgnored private var lidRequested = false
    @ObservationIgnored private var lidRetryPending = false
    /// Talks to the helper off the main thread, in order.
    private static let lidQueue = DispatchQueue(label: "com.petrbytes.halcyon.keepawake.lid")

    private init() {
        hotKey = GlobalHotKey(id: 2)   // 1 is the widget HUD's
    }

    // MARK: Settings

    /// UserDefaults keys (Settings › Keep Awake and the panel's Keep Awake tab).
    enum Keys {
        /// Int, minutes; 0 means until turned off. The length the switch and the shortcut use.
        static let durationMinutes = "keepAwake.durationMinutes"
        /// Bool, default on: the display stays on too, not just the Mac.
        static let keepDisplayOn = "keepAwake.keepDisplayOn"
        /// Bool, default off: the global shortcut is registered.
        static let shortcutEnabled = "keepAwake.shortcutEnabled"
        /// Data, a JSON KeyCombo.
        static let shortcut = "keepAwake.shortcut"
        /// Bool, default off: turn on whenever Halcyon starts.
        static let startAtLaunch = "keepAwake.startAtLaunch"
        /// Bool, default on: turn off when the battery runs low (on battery power only).
        static let stopOnLowBattery = "keepAwake.stopOnLowBattery"
        /// Int, percent, default 20.
        static let lowBatteryPercent = "keepAwake.lowBatteryPercent"
        /// Bool, default off: stay awake with the lid closed too (through the helper).
        static let lidClosed = "keepAwake.lidClosed"
        /// Bool, default on: a sun replaces the menu bar icon while it's on.
        static let menuBarIndicator = "keepAwake.menuBarIndicator"
    }

    /// The lengths offered, in minutes. 0 is "until turned off".
    static let durations = [15, 30, 60, 120, 240, 480, 0]
    static let lowBatteryChoices = [10, 20, 30, 50]

    /// ⌃⌥⌘A ("awake"). Only registered once the person turns the shortcut on.
    static let defaultShortcut = KeyCombo(keyCode: UInt32(kVK_ANSI_A),
                                          carbonModifiers: UInt32(controlKey | optionKey | cmdKey),
                                          display: "⌃⌥⌘A")

    static var durationMinutes: Int { int(Keys.durationMinutes, default: 0) }
    static var keepDisplayOn: Bool { bool(Keys.keepDisplayOn, default: true) }
    static var lidClosed: Bool { bool(Keys.lidClosed, default: false) }
    static var shortcutEnabled: Bool { bool(Keys.shortcutEnabled, default: false) }
    static var startAtLaunch: Bool { bool(Keys.startAtLaunch, default: false) }
    static var stopOnLowBattery: Bool { bool(Keys.stopOnLowBattery, default: true) }
    static var lowBatteryPercent: Int { int(Keys.lowBatteryPercent, default: 20) }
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

    private static func int(_ key: String, default value: Int) -> Int {
        UserDefaults.standard.object(forKey: key) as? Int ?? value
    }

    /// True if this Mac has a battery (checked once).
    static let hasBattery = Battery.read() != nil

    // MARK: Control

    /// Once at launch: registers the shortcut and starts if set to.
    func setUp() {
        hotKey.onPress = { KeepAwake.shared.toggle() }
        applySettings()
        if Self.startAtLaunch { turnOn() }
    }

    /// Re-reads the settings: the shortcut, the display, the battery watch. Cheap enough to
    /// run on every preferences change.
    func applySettings() {
        hotKey.register(Self.shortcutEnabled ? Self.shortcut : nil)
        guard isActive else { return }
        updateDisplayAssertion()
        updateBatteryWatch()
        updateLid()
    }

    func toggle() {
        if isActive { turnOff() } else { turnOn() }
    }

    /// Turns on (or restarts) for `minutes`: 0 until turned off, nil the length from settings.
    func turnOn(minutes: Int? = nil) {
        let length = max(0, minutes ?? Self.durationMinutes)
        stopNote = nil
        if systemAssertion == nil { systemAssertion = Self.takeAssertion(Self.preventSystemSleep) }
        guard systemAssertion != nil else {
            stopNote = "macOS didn't allow Halcyon to keep the Mac awake."
            return
        }
        isActive = true
        sessionMinutes = length
        endsAt = length > 0 ? Date().addingTimeInterval(TimeInterval(length) * 60) : nil
        scheduleEnd()
        updateDisplayAssertion()
        updateBatteryWatch()
        updateLid()
    }

    func turnOff() {
        Self.release(&systemAssertion)
        Self.release(&displayAssertion)
        endTimer?.invalidate()
        endTimer = nil
        batteryTimer?.invalidate()
        batteryTimer = nil
        isActive = false
        endsAt = nil
        updateActivity()
        updateLid()
    }

    // MARK: Power assertions

    // kIOPMAssertionTypePreventUserIdleSystemSleep and ...DisplaySleep, spelled out: the C
    // headers define them with CFSTR, which Swift doesn't always import.
    private static let preventSystemSleep = "PreventUserIdleSystemSleep"
    private static let preventDisplaySleep = "PreventUserIdleDisplaySleep"

    private static func takeAssertion(_ type: String) -> IOPMAssertionID? {
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "Halcyon Keep Awake" as CFString, &id)
        return result == kIOReturnSuccess ? id : nil
    }

    private static func release(_ assertion: inout IOPMAssertionID?) {
        if let id = assertion { IOPMAssertionRelease(id) }
        assertion = nil
    }

    private func updateDisplayAssertion() {
        if isActive && Self.keepDisplayOn {
            if displayAssertion == nil { displayAssertion = Self.takeAssertion(Self.preventDisplaySleep) }
        } else {
            Self.release(&displayAssertion)
        }
        updateActivity()
    }

    /// While the display is kept on: tell macOS the user is active now and every 30 s, so the
    /// screen saver and the idle lock don't start (the shortest screen saver delay is 1 min).
    private func updateActivity() {
        guard isActive && Self.keepDisplayOn else {
            activityTimer?.invalidate()
            activityTimer = nil
            if activityAssertion != 0 { IOPMAssertionRelease(activityAssertion) }
            activityAssertion = 0
            return
        }
        guard activityTimer == nil else { return }
        let timer = Timer(timeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { KeepAwake.shared.declareActivity() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        activityTimer = timer
        declareActivity()
    }

    private func declareActivity() {
        // Reuses the same assertion each time; macOS times it out by itself.
        IOPMAssertionDeclareUserActivity("Halcyon Keep Awake" as CFString, kIOPMUserActiveLocal,
                                         &activityAssertion)
    }

    // MARK: Lid closed

    /// Holds or lets go of "awake with the lid closed": asks the helper now and every 30 s.
    private func updateLid() {
        if isActive && Self.lidClosed {
            guard lidTimer == nil else { return }
            let timer = Timer(timeInterval: 30, repeats: true) { _ in
                MainActor.assumeIsolated { KeepAwake.shared.sendLid(true) }
            }
            timer.tolerance = 5
            RunLoop.main.add(timer, forMode: .common)
            lidTimer = timer
            sendLid(true)
        } else {
            lidTimer?.invalidate()
            lidTimer = nil
            if lidRequested { sendLid(false) }
            if lidNote != nil { lidNote = nil }
        }
    }

    private func sendLid(_ on: Bool) {
        lidRequested = on
        Self.lidQueue.async {
            let client = HelperClient()
            client.timeout = 3
            let ok = (try? client.send(HelperRequest(cmd: .setLidAwake, on: on)))?.ok == true
            guard on else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { KeepAwake.shared.lidAnswered(ok: ok) }
            }
        }
    }

    private func lidAnswered(ok: Bool) {
        guard lidTimer != nil else { return }   // turned off meanwhile
        let note: String? = ok ? nil
            : "Staying awake with the lid closed needs Halcyon's helper, installed and up to date."
        if lidNote != note { lidNote = note }
        // While it fails (helper missing or being installed), try again soon.
        if !ok && !lidRetryPending {
            lidRetryPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                MainActor.assumeIsolated {
                    let awake = KeepAwake.shared
                    awake.lidRetryPending = false
                    if awake.lidTimer != nil && awake.lidNote != nil { awake.sendLid(true) }
                }
            }
        }
    }

    /// At quit: waits for the last message to the helper, so sleep comes back right away.
    func finishPendingWork() {
        Self.lidQueue.sync {}
    }

    // MARK: Timers

    private func scheduleEnd() {
        endTimer?.invalidate()
        endTimer = nil
        guard let endsAt else { return }
        // A fire date, not an interval: after the Mac slept anyway (lid closed), an end time
        // that passed during sleep fires right after waking.
        let timer = Timer(fire: endsAt, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { KeepAwake.shared.turnOff() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        endTimer = timer
    }

    private func updateBatteryWatch() {
        guard isActive, Self.stopOnLowBattery, Self.hasBattery else {
            batteryTimer?.invalidate()
            batteryTimer = nil
            return
        }
        guard batteryTimer == nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { KeepAwake.shared.checkBattery() }
        }
        timer.tolerance = 15
        RunLoop.main.add(timer, forMode: .common)
        batteryTimer = timer
        checkBattery()
    }

    private func checkBattery() {
        guard isActive, let battery = Battery.read(), battery.onBattery,
              battery.percent <= Self.lowBatteryPercent else { return }
        turnOff()
        stopNote = "Turned off at \(battery.percent)% battery, so your Mac can sleep."
    }

    // MARK: Text

    /// "Until 3:45 PM" or "Until you turn it off".
    var untilText: String {
        guard let endsAt else { return "Until you turn it off" }
        return "Until " + endsAt.formatted(date: .omitted, time: .shortened)
    }

    /// "1 h 20 min left", for a session with an end time.
    func remainingText(now: Date = Date()) -> String? {
        guard let endsAt else { return nil }
        let minutes = max(1, Int((endsAt.timeIntervalSince(now) / 60).rounded(.up)))
        if minutes < 60 { return "\(minutes) min left" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) h left" : "\(hours) h \(rest) min left"
    }

    /// "15 min", "1 hour", "Until turned off".
    static func title(minutes: Int) -> String {
        switch minutes {
        case 0: return "Until turned off"
        case ..<60: return "\(minutes) min"
        case 60: return "1 hour"
        default: return minutes % 60 == 0 ? "\(minutes / 60) hours" : "\(minutes) min"
        }
    }

    /// "15m", "1h", "∞": for the small chips in the panel.
    static func shortTitle(minutes: Int) -> String {
        switch minutes {
        case 0: return "∞"
        case ..<60: return "\(minutes)m"
        default: return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes)m"
        }
    }
}

/// The internal battery's charge, read from IOKit's power sources.
enum Battery {
    struct Reading {
        let percent: Int
        /// Running on the battery, not on the power adapter.
        let onBattery: Bool
    }

    /// Nil on a Mac without a battery.
    static func read() -> Reading? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                    as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            else { continue }
            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let maximum = description[kIOPSMaxCapacityKey] as? Int ?? 100
            let state = description[kIOPSPowerSourceStateKey] as? String
            return Reading(percent: maximum > 0 ? current * 100 / maximum : current,
                           onBattery: state == kIOPSBatteryPowerValue)
        }
        return nil
    }
}
