import AppKit
import Combine
@preconcurrency import FanControlCore
import FanControlEngine
import Foundation
import SwiftUI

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
    private let io = DispatchQueue(label: "MacFanControl.fan-io", qos: .userInitiated)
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
            library = try store.load() ?? ProfileLibrary.makeDefault(sensorIDs: ["virtual.cpu.max"])
        } catch {
            library = ProfileLibrary.makeDefault(sensorIDs: ["virtual.cpu.max"])
            lastError = "Could not read saved profiles (\(error.localizedDescription)). Starting with defaults."
        }
        if library.profiles.isEmpty { library = ProfileLibrary.makeDefault(sensorIDs: ["virtual.cpu.max"]) }
        if library.activeProfile?.id != library.activeProfileID {
            library.activeProfileID = library.profiles.first?.id
        }
        if let startupMessage { lastError = startupMessage }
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

    private func step() async {
        let service = self.service
        let snapshot: ([Sensor], [Fan], Bool)
        do {
            snapshot = try await onIO { (try service.listSensors(), try service.listFans(), service.canControlFans) }
        } catch {
            setIOError(error)
            return
        }
        sensors = snapshot.0
        fans = snapshot.1
        canControlFans = snapshot.2

        let profile = activeProfile
        if profile.id != lastActiveProfileID {
            controller.reset()
            lastActiveProfileID = profile.id
        }
        var readings: [String: Double] = [:]
        for s in sensors { readings[s.id] = s.celsius }
        let inputs = fans.map { FanInput(key: String($0.id), minRPM: $0.minRPM, maxRPM: $0.maxRPM) }
        let trusted = Set(sensors.filter(\.isReliable).map(\.id))
        let commands = controller.tick(profile: profile, readings: readings, fans: inputs,
                                       emergencySensorIDs: trusted)

        curveTemperatures = controller.curveTemperatures
        curveOutputs = controller.curveOutputs
        emergencyActive = controller.emergencyActive
        var percents: [Int: Double] = [:]
        for case .target(fanKey: let key, rpm: _, percent: let percent) in commands {
            if let id = Int(key) { percents[id] = percent }
        }
        commandedPercent = percents

        guard canControlFans else {
            clearIOError()
            return
        }
        if let wait = retryWritesAfter, Date() < wait { return }
        retryWritesAfter = nil
        let toSend = commands.compactMap { cmd -> (Int, FanCommand)? in
            guard let id = Int(cmd.fanKey), let fan = fans.first(where: { $0.id == id }) else { return nil }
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
    }

    func addProfile() {
        let p = Profile.makeDefault(name: uniqueProfileName("New profile"), sensorIDs: ["virtual.cpu.max"])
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
                                      sensorIDs: ["virtual.cpu.max"])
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

    // MARK: - Derived values for display

    func sensor(id: String) -> Sensor? { sensors.first { $0.id == id } }

    /// The temperature shown in the menu bar.
    var headlineTemperature: Double? {
        sensor(id: "virtual.cpu.max")?.celsius ?? sensor(id: "virtual.all.max")?.celsius
            ?? sensors.map(\.celsius).max()
    }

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
