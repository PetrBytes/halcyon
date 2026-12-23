import AppKit
import Combine
@preconcurrency import FanControlCore
import FanControlEngine
import Foundation
import SwiftUI
import SystemMetrics

/// The app's single source of truth. Views read its @Published properties and call its methods.
///
/// Every second (configurable) it:
///   1. reads sensors and fans from the FanService on a background queue,
///   2. asks CurveController what each fan should do,
///   3. sends only the commands that changed (plus a periodic keep-alive) back to the service.
@MainActor
final class AppModel: ObservableObject {
    // Live hardware state
    @Published private(set) var sensors: [Sensor] = []
    @Published private(set) var fans: [Fan] = []
    @Published private(set) var curveTemperatures: [UUID: Double] = [:]
    @Published private(set) var curveOutputs: [UUID: Double] = [:]
    @Published private(set) var commandedPercent: [Int: Double] = [:]
    @Published private(set) var emergencyActive = false
    @Published private(set) var lastError: String?
    @Published private(set) var canControlFans = false
    /// "Boost": every fan at full speed until turned off (like TG Pro / iStat Menus).
    /// Not saved, so a restart always starts in normal control.
    @Published private(set) var boostActive = false

    // Settings
    @Published var library: ProfileLibrary {
        didSet { if library != oldValue { scheduleSave() } }
    }

    let service: FanService
    let isMock: Bool
    /// Hooks for installing / removing the privileged helper (set by ServiceFactory).
    let installHelper: (() throws -> Void)?
    let uninstallHelper: (() throws -> Void)?
    @Published private(set) var helperBusy = false

    private let controller = CurveController()
    private let store: ProfileStore
    private let io = DispatchQueue(label: "Halcyon.fan-io", qos: .userInitiated)
    private var loopTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var lastSent: [Int: (command: FanCommand, at: Date)] = [:]
    private var lastActiveProfileID: UUID?
    /// After a failed write (e.g. the helper's overheat protection), wait before trying again.
    private var retryWritesAfter: Date?

    init(service: FanService, isMock: Bool, installHelper: (() throws -> Void)? = nil,
         uninstallHelper: (() throws -> Void)? = nil, startupMessage: String? = nil,
         store: ProfileStore = .defaultStore()) {
        self.service = service
        self.isMock = isMock
        self.installHelper = installHelper
        self.uninstallHelper = uninstallHelper
        self.store = store
        do {
            library = try store.load() ?? ProfileLibrary.makeDefault(sensorIDs: [SensorCatalog.cpuSensorID])
        } catch {
            library = ProfileLibrary.makeDefault(sensorIDs: [SensorCatalog.cpuSensorID])
            lastError = "Could not read saved profiles (\(error.localizedDescription)). Starting with defaults."
        }
        if library.profiles.isEmpty { library = ProfileLibrary.makeDefault(sensorIDs: [SensorCatalog.cpuSensorID]) }
        let migrated = Self.migrateToWeightedCPU(&library)
        if library.activeProfile?.id != library.activeProfileID {
            library.activeProfileID = library.profiles.first?.id
        }
        if let startupMessage { lastError = startupMessage }
        if migrated { scheduleSave() }
    }

    // MARK: - Control loop

    func start() {
        guard loopTask == nil else { return }
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.step()
                let interval = max(0.5, self.library.updateInterval)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    /// Hand every fan back to macOS. Called on quit; blocks briefly on purpose.
    func shutdown() {
        loopTask?.cancel()
        loopTask = nil
        saveNow()
        let service = self.service
        io.sync { try? service.setAllAuto() }
    }

    /// Runs `work` on the background I/O queue and returns its result.
    private func onIO<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            io.async { cont.resume(with: Result { try work() }) }
        }
    }

    private var stepping = false

    private func step() async {
        guard !stepping else { return }
        stepping = true
        defer { stepping = false }
        let service = self.service
        let snapshot: ([Sensor], [Fan], Bool)
        do {
            snapshot = try await onIO { (try service.listSensors(), try service.listFans(), service.canControlFans) }
        } catch {
            setIOError(error)
            return
        }
        let newSensors = snapshot.0, newFans = snapshot.1
        if canControlFans != snapshot.2 { canControlFans = snapshot.2 }

        let profile = activeProfile
        if profile.id != lastActiveProfileID {
            controller.reset()
            lastActiveProfileID = profile.id
        }
        var readings: [String: Double] = [:]
        readings.reserveCapacity(newSensors.count)
        // The emergency check follows the CPU temperature, not single cores: a core can spike
        // past the limit for a moment, and the helper's own overheat backstop (100 °C held for
        // a few seconds) covers a core that really runs away.
        var trusted = Set<String>()
        for s in newSensors {
            readings[s.id] = s.celsius
            if s.isReliable, Self.countsForEmergency(s) { trusted.insert(s.id) }
        }
        let inputs = newFans.map { FanInput(key: String($0.id), minRPM: $0.minRPM, maxRPM: $0.maxRPM) }
        var commands = controller.tick(profile: profile, readings: readings, fans: inputs,
                                       emergencySensorIDs: trusted)
        if boostActive && canControlFans {
            commands = newFans.map { .target(fanKey: String($0.id), rpm: $0.maxRPM, percent: 100) }
        }
        alerts.check(sensors: newSensors)
        var percents: [Int: Double] = [:]
        for case .target(fanKey: let key, rpm: _, percent: let percent) in commands {
            if let id = Int(key) { percents[id] = percent }
        }
        if emergencyActive != controller.emergencyActive { emergencyActive = controller.emergencyActive }
        publish(sensors: newSensors, fans: newFans, percents: percents)

        guard canControlFans else {
            clearIOError()
            return
        }
        if let wait = retryWritesAfter, Date() < wait { return }
        retryWritesAfter = nil
        let toSend = commands.compactMap { cmd -> (Int, FanCommand)? in
            guard let id = Int(cmd.fanKey), let fan = newFans.first(where: { $0.id == id }) else { return nil }
            return shouldSend(cmd, fan: fan) ? (id, cmd) : nil
        }
        guard !toSend.isEmpty else {
            clearIOError()
            return
        }
        do {
            try await onIO {
                for (id, cmd) in toSend {
                    switch cmd {
                    case .auto: try service.setAuto(fanID: id)
                    case .target(_, let rpm, _): try service.setFanTarget(fanID: id, rpm: rpm)
                    }
                }
            }
            let now = Date()
            for (id, cmd) in toSend { lastSent[id] = (cmd, now) }
            clearIOError()
        } catch {
            setIOError(error)
            for (id, _) in toSend { lastSent[id] = nil }
            retryWritesAfter = Date().addingTimeInterval(10)
        }
    }

    nonisolated static func countsForEmergency(_ s: Sensor) -> Bool {
        if s.id == SensorCatalog.cpuSensorID { return true }
        if s.id == "virtual.all.max" { return false }
        return s.group != .cpu
    }

    /// Curves made before v0.3.1 followed the hottest CPU key, which one odd SMC key could
    /// hold at 98 °C on its own. Once, move them to the weighted CPU temperature.
    private static let migratedCPUKey = "migratedToWeightedCPU"
    private static func migrateToWeightedCPU(_ library: inout ProfileLibrary) -> Bool {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: migratedCPUKey) else { return false }
        defaults.set(true, forKey: migratedCPUKey)
        for p in library.profiles.indices {
            for c in library.profiles[p].curves.indices {
                library.profiles[p].curves[c].sensorIDs = library.profiles[p].curves[c].sensorIDs
                    .map { $0 == "virtual.cpu.max" ? SensorCatalog.cpuSensorID : $0 }
            }
        }
        return true
    }

    /// What the emergency banner says, matched to what the fans are really doing.
    var emergencyNotice: String? {
        guard emergencyActive else { return nil }
        let hot = sensors.filter { $0.isReliable && Self.countsForEmergency($0) }.max { $0.celsius < $1.celsius }
        let what = hot.map { "\($0.name) is at \(Format.temp($0.celsius))" } ?? "A sensor reached the emergency temperature"
        let manual = fans.filter(\.isManual)
        if manual.isEmpty {
            return "\(what). Halcyon isn't controlling any fan, so macOS is cooling the Mac."
        }
        let atFull = manual.allSatisfy { ($0.targetRPM ?? $0.currentRPM) >= $0.maxRPM - 100 }
        return atFull ? "\(what). The fans Halcyon controls are at full speed."
                      : "\(what). Moving the fans Halcyon controls to full speed."
    }

    // MARK: - Publishing (kept cheap: SwiftUI re-renders every observer on each change)

    /// True while the main window or the menu bar popover is on screen. When nothing is
    /// visible the loop keeps controlling the fans but only updates the menu bar text.
    var windowVisible = true { didSet { uiVisible = windowVisible || popoverVisible || hudVisible } }
    var popoverVisible = false { didSet { uiVisible = windowVisible || popoverVisible || hudVisible } }
    /// True while the widget HUD is on screen (set by HUDSetup).
    var hudVisible = false { didSet { uiVisible = windowVisible || popoverVisible || hudVisible } }
    private(set) var uiVisible = true {
        // Catch up on what changed while nothing showed it. Not forced: re-publishing equal
        // values would redraw every view that reads the model each time a panel opens.
        didSet {
            guard uiVisible != oldValue else { return }
            DebugHooks.log("model publishing \(uiVisible ? "on" : "off") (window \(windowVisible), panel \(popoverVisible), hud \(hudVisible))")
            if uiVisible { publish(sensors: latestSensors, fans: latestFans, percents: latestPercents) }
        }
    }
    /// Small separate object so the menu bar label doesn't re-render on every model change.
    let menuBar = MenuBarState()
    let updater = Updater()
    private var latestSensors: [Sensor] = []
    private var latestFans: [Fan] = []
    private var latestPercents: [Int: Double] = [:]

    /// When live values (temperatures, fan speeds, curve outputs) last went out to the views.
    private var livePublishedAt: TimeInterval = 0

    private func publish(sensors newSensors: [Sensor], fans newFans: [Fan], percents: [Int: Double], force: Bool = false) {
        latestSensors = newSensors; latestFans = newFans; latestPercents = percents
        let headline = newSensors.first { $0.id == SensorCatalog.cpuSensorID }?.celsius
            ?? newSensors.first { $0.id == "virtual.all.max" }?.celsius
        menuBar.update(temperature: headline, rpm: newFans.first?.currentRPM)
        guard uiVisible || force else { return }
        // Only publish what the UI would show differently: a whole degree (as shown), 1 rpm,
        // 0.1 %. Values that only drift go out at most once per `LivePace` (2 s by default),
        // since each publish redraws every view that shows them; a change of mode, target or
        // sensor list goes out at once, so a click shows its result straight away.
        let now = ProcessInfo.processInfo.systemUptime
        let live = force || now - livePublishedAt >= Double(LivePace.seconds) - 0.25
        var published = false
        if force || !Self.sameForDisplay(sensors, newSensors, values: live) { sensors = newSensors; published = true }
        if force || !Self.sameForDisplay(fans, newFans, values: live) { fans = newFans; published = true }
        if live {
            if force || !Self.close(commandedPercent, percents) { commandedPercent = percents; published = true }
            if force || !Self.close(curveTemperatures, controller.curveTemperatures) {
                curveTemperatures = controller.curveTemperatures
                published = true
            }
            if force || !Self.close(curveOutputs, controller.curveOutputs) { curveOutputs = controller.curveOutputs; published = true }
        }
        if live && published { livePublishedAt = now }
    }

    /// Same sensors, and (with `values`) the same temperatures to the whole degree shown.
    private static func sameForDisplay(_ a: [Sensor], _ b: [Sensor], values: Bool = true) -> Bool {
        guard a.count == b.count else { return false }
        for (x, y) in zip(a, b) where x.id != y.id || x.isReliable != y.isReliable
            || (values && shownDegrees(x.celsius) != shownDegrees(y.celsius)) {
            return false
        }
        return true
    }

    /// A temperature as the views show it: whole degrees in the user's unit.
    private static func shownDegrees(_ celsius: Double) -> Int {
        Int((Format.fahrenheit ? celsius * 9 / 5 + 32 : celsius).rounded())
    }

    /// Same fans in the same modes, and (with `values`) the same speeds.
    private static func sameForDisplay(_ a: [Fan], _ b: [Fan], values: Bool = true) -> Bool {
        guard a.count == b.count else { return false }
        for (x, y) in zip(a, b) where x.id != y.id || x.isManual != y.isManual
            || abs((x.targetRPM ?? -1) - (y.targetRPM ?? -1)) >= 1 || x.minRPM != y.minRPM || x.maxRPM != y.maxRPM
            || (values && abs(x.currentRPM - y.currentRPM) >= 1) {
            return false
        }
        return true
    }

    private static func close<K: Hashable>(_ a: [K: Double], _ b: [K: Double]) -> Bool {
        guard a.count == b.count else { return false }
        for (k, v) in a { guard let w = b[k], abs(v - w) < 0.1 else { return false } }
        return true
    }

    /// Avoids flooding the helper: resend only on a real change, when the fan's actual mode
    /// disagrees with what we want, or every 5 s as a keep-alive (the helper reverts to Auto
    /// if it hears nothing for 15 s).
    private func shouldSend(_ cmd: FanCommand, fan: Fan) -> Bool {
        guard let last = lastSent[fan.id] else { return true }
        switch (cmd, last.command) {
        case (.auto, .auto):
            return fan.isManual && Date().timeIntervalSince(last.at) > 5
        case let (.target(_, rpm, _), .target(_, lastRPM, _)):
            return abs(rpm - lastRPM) >= 25 || !fan.isManual || Date().timeIntervalSince(last.at) > 5
        default:
            return true
        }
    }

    // MARK: - Profiles

    var activeProfile: Profile {
        get { library.activeProfile ?? Profile.makeDefault() }
        set {
            if let i = library.profiles.firstIndex(where: { $0.id == newValue.id }) {
                library.profiles[i] = newValue
            }
        }
    }

    func selectProfile(_ id: UUID) {
        library.activeProfileID = id
        loopNow()
    }

    func addProfile() {
        let p = Profile.makeDefault(name: uniqueProfileName("New profile"), sensorIDs: [SensorCatalog.cpuSensorID])
        library.profiles.append(p)
        library.activeProfileID = p.id
    }

    func duplicateActiveProfile() {
        let copy = activeProfile.duplicated(name: uniqueProfileName(activeProfile.name + " copy"))
        library.profiles.append(copy)
        library.activeProfileID = copy.id
    }

    func deleteProfile(_ id: UUID) {
        guard library.profiles.count > 1 else { return }
        library.profiles.removeAll { $0.id == id }
        if library.activeProfileID == id { library.activeProfileID = library.profiles.first?.id }
    }

    func importProfile(from url: URL) {
        do {
            var p = try ProfileStore.importProfile(from: url)
            p.name = uniqueProfileName(p.name)
            library.profiles.append(p)
            library.activeProfileID = p.id
        } catch {
            lastError = "Import failed: \(error.localizedDescription)"
        }
    }

    func exportActiveProfile(to url: URL) {
        do { try ProfileStore.export(activeProfile, to: url) } catch {
            lastError = "Export failed: \(error.localizedDescription)"
        }
    }

    private func uniqueProfileName(_ base: String) -> String {
        let names = Set(library.profiles.map(\.name))
        if !names.contains(base) { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    // MARK: - Curves

    @discardableResult
    func addCurve() -> UUID {
        var c = FanCurve.defaultCurve(name: "Curve \(activeProfile.curves.count + 1)",
                                      sensorIDs: [SensorCatalog.cpuSensorID])
        c.id = UUID()
        activeProfile.curves.append(c)
        return c.id
    }

    func deleteCurve(_ id: UUID) {
        var p = activeProfile
        p.curves.removeAll { $0.id == id }
        for i in p.fans.indices where p.fans[i].curveID == id {
            p.fans[i].curveID = nil
            p.fans[i].mode = .auto
        }
        activeProfile = p
    }

    func curveBinding(_ id: UUID) -> Binding<FanCurve> {
        Binding(
            get: { [weak self] in
                self?.activeProfile.curves.first { $0.id == id } ?? FanCurve.defaultCurve()
            },
            set: { [weak self] newValue in
                guard let self, let i = self.activeProfile.curves.firstIndex(where: { $0.id == id }) else { return }
                self.activeProfile.curves[i] = newValue
            })
    }

    // MARK: - Fans

    func fanSettingBinding(_ fanID: Int) -> Binding<FanSetting> {
        Binding(
            get: { [weak self] in
                self?.activeProfile.setting(for: String(fanID)) ?? FanSetting(fanKey: String(fanID))
            },
            set: { [weak self] newValue in
                self?.activeProfile.updateSetting(newValue)
            })
    }

    /// Convenience used by the menu bar: put every fan on Auto in the current profile.
    func setAllFansAuto() {
        var p = activeProfile
        for fan in fans {
            var s = p.setting(for: String(fan.id))
            s.mode = .auto
            p.updateSetting(s)
        }
        activeProfile = p
    }

    /// Full speed on every fan, or back to the profile.
    func toggleBoost() {
        guard canControlFans || boostActive else { return }
        boostActive.toggle()
        lastSent.removeAll()   // apply right away, not at the next keep-alive
        loopNow()
    }

    /// Runs a control step now instead of waiting for the next tick.
    private func loopNow() {
        Task { await step() }
    }

    let alerts = TemperatureAlerts()

    // MARK: - Derived values for display

    func sensor(id: String) -> Sensor? { sensors.first { $0.id == id } }


    // MARK: - Helper

    func runHelperInstall() { runHelperAction(installHelper) }
    func runHelperUninstall() {
        // Hand the fans back first; once the helper is gone nothing else can.
        let service = self.service
        io.async { try? service.setAllAuto() }
        runHelperAction(uninstallHelper)
    }

    private func runHelperAction(_ action: (() throws -> Void)?) {
        guard let action, !helperBusy else { return }
        helperBusy = true
        Task {
            do {
                try await onIO { try action() }
                lastSent.removeAll()
                if !lastErrorIsIO { lastError = nil }
            } catch HelperInstaller.InstallError.cancelled {
                // User clicked Cancel in the password dialog: nothing to report.
            } catch {
                lastError = error.localizedDescription
                lastErrorIsIO = false
            }
            helperBusy = false
        }
    }

    func clearError() { lastError = nil; lastErrorIsIO = false }

    /// Errors from talking to the hardware clear themselves once a later update succeeds.
    /// Other errors (saving, importing) stay until dismissed.
    private var lastErrorIsIO = false

    private func setIOError(_ error: Error) {
        lastError = error.localizedDescription
        lastErrorIsIO = true
    }

    private func clearIOError() {
        if lastErrorIsIO { lastError = nil; lastErrorIsIO = false }
    }

    // MARK: - Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func saveNow() {
        do { try store.save(library) } catch {
            lastError = "Could not save profiles: \(error.localizedDescription)"
        }
    }
}

/// What the menu bar item shows. Publishes only when the shown text would change.
///
/// Each change redraws the menu bar item, which costs Control Center and the WindowServer as
/// well as Halcyon, so the text follows real moves only: a reading must move most of a degree
/// (or 30 rpm) away from the one shown, and the text changes at most every two seconds. Plain
/// rounding redrew it every second while a reading hovered around a half degree.
@MainActor
final class MenuBarState: ObservableObject {
    @Published private(set) var temperature: Int?
    @Published private(set) var rpm: Int?
    private var lastChange: TimeInterval = -.infinity

    static let minimumInterval: TimeInterval = 2

    func update(temperature t: Double?, rpm r: Double?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard now - lastChange >= Self.minimumInterval else { return }
        let ti = Self.shown(t, current: temperature, step: 1, margin: 0.8)
        let ri = Self.shown(r, current: rpm, step: 10, margin: 30)
        guard ti != temperature || ri != rpm else { return }
        lastChange = now
        if ti != temperature { temperature = ti }
        if ri != rpm { rpm = ri }
    }

    /// The value to show: `current` while `value` stays within `margin` of it, otherwise
    /// `value` rounded to `step`.
    nonisolated static func shown(_ value: Double?, current: Int?, step: Double, margin: Double) -> Int? {
        guard let value else { return nil }
        if let current, abs(value - Double(current)) < margin { return current }
        return Int((value / step).rounded() * step)
    }
}
