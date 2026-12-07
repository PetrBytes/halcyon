import AppKit
import CoreAudio
import Foundation
import Observation

/// One app in the mixer.
public struct MixerApp: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let bundleURL: URL?
    public var isPlaying: Bool
    /// 0...AudioMixer.maxVolume (1 = unchanged).
    public var volume: Double
    public var muted: Bool
}

/// A saved per-app setting, keyed by bundle ID.
struct AppAudioSetting: Codable, Equatable {
    var volume: Double = 1
    var muted = false
    var isDefault: Bool { abs(volume - 1) < 0.005 && !muted }
}

/// The Mac's volume mixer: output device, master volume and per-app volume.
///
/// Cost model:
///  - With no panel open and every app at 100%, nothing is registered at all.
///  - While a panel is open, Core Audio notifications (not polling) keep it current.
///  - An app below or above 100% gets a process tap while it plays, and for a minute
///    after it goes quiet, then the tap is removed until it plays again.
@MainActor @Observable
public final class AudioMixer {
    public static let shared = AudioMixer()
    /// Apps can be boosted to 150%.
    public static let maxVolume = 1.5
    /// How long an adjusted app keeps its tap after it stops playing.
    static let idleTapTimeout: TimeInterval = 60

    public private(set) var outputs: [AudioOutputDevice] = []
    public private(set) var defaultOutput: AudioDeviceID = AudioObjectID.unknownObject
    public private(set) var masterVolume: Double = 0
    public private(set) var masterMuted = false
    public private(set) var masterAvailable = false
    public private(set) var apps: [MixerApp] = []
    public private(set) var permission: CapturePermission = .unknown
    public private(set) var lastError: String?
    /// Per-app volume needs macOS 14.2 (process taps).
    public let perAppSupported: Bool

    @ObservationIgnored private var settings: [String: AppAudioSetting]
    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var systemListeners: [PropertyListener] = []
    @ObservationIgnored private var volumeListeners: [PropertyListener] = []
    @ObservationIgnored private var processListeners: [AudioObjectID: PropertyListener] = [:]
    @ObservationIgnored private var identities: [pid_t: AudioAppIdentity] = [:]
    @ObservationIgnored private var lastPlaying: [String: Date] = [:]
    @ObservationIgnored private var groups: [String: (identity: AudioAppIdentity, objects: [AudioObjectID], playing: Bool)] = [:]
    @ObservationIgnored private var reconcileQueued = false
    @ObservationIgnored private var idleTimer: Timer?
    @ObservationIgnored private var saveWork: DispatchWorkItem?
    private let engine: AnyObject?
    @ObservationIgnored private var permissionRequested = false

    private static let settingsKey = "mixer.apps"

    private init() {
        if #available(macOS 14.2, *) {
            perAppSupported = true
            let engine = TapEngine()
            self.engine = engine
            engine.onError = { message in
                MainActor.assumeIsolated { AudioMixer.shared.lastError = message }
            }
        } else {
            perAppSupported = false
            engine = nil
        }
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let saved = try? JSONDecoder().decode([String: AppAudioSetting].self, from: data) {
            settings = saved.filter { !$0.value.isDefault }
        } else {
            settings = [:]
        }
    }

    // MARK: Lifecycle

    /// Call once at launch: re-applies saved app volumes (only if there are any).
    public func start() {
        permission = AudioCapturePermission.status()
        updateListening()
        if hasAdjustedApps { reconcile() }
    }

    /// Call at quit: removes every tap so no app is left muted.
    public func shutdown() {
        if #available(macOS 14.2, *) { (engine as? TapEngine)?.stopAll() }
    }

    /// Keeps the mixer live while the calling task runs (SwiftUI `.task { }`).
    public func demand() async {
        viewers += 1
        if viewers == 1 {
            permission = AudioCapturePermission.status()
            refreshDevices()
            updateListening()
            reconcile()
        }
        defer {
            viewers -= 1
            if viewers == 0 { updateListening() }
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3600))
        }
    }

    // MARK: Output device and master volume

    public func selectOutput(_ device: AudioOutputDevice) {
        guard OutputDevices.setDefaultOutput(device.id) else { return }
        defaultOutput = device.id
        refreshMaster()
    }

    public func setMasterVolume(_ value: Double) {
        OutputDevices.setVolume(Float(value), of: defaultOutput)
        masterVolume = value
        if value > 0 { masterMuted = false }
    }

    public func toggleMasterMute() {
        OutputDevices.setMuted(!masterMuted, defaultOutput)
        masterMuted.toggle()
    }

    public var currentOutput: AudioOutputDevice? { outputs.first { $0.id == defaultOutput } }

    // MARK: Apps

    public func setVolume(_ value: Double, for appID: String) {
        let v = min(max(value, 0), Self.maxVolume)
        update(appID) { $0.volume = v }
    }

    public func toggleMute(for appID: String) {
        update(appID) { $0.muted.toggle() }
    }

    public func reset(_ appID: String) {
        update(appID) { $0 = AppAudioSetting() }
    }

    /// Asks macOS for the System Audio Recording permission (shows the system prompt once).
    public func requestPermission() {
        AudioCapturePermission.request { [weak self] granted in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.permission = granted ? .authorized : .denied
                self.reconcile()
            }
        }
    }

    /// Opens System Settings at Screen & System Audio Recording.
    public func openPermissionSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
        NSWorkspace.shared.open(url)
    }

    private func update(_ appID: String, _ change: (inout AppAudioSetting) -> Void) {
        var setting = settings[appID] ?? AppAudioSetting()
        let wasDefault = setting.isDefault
        change(&setting)
        settings[appID] = setting.isDefault ? nil : setting
        if let i = apps.firstIndex(where: { $0.id == appID }) {
            apps[i].volume = setting.volume
            apps[i].muted = setting.muted
        }
        scheduleSave()
        if permission == .unknown, !setting.isDefault, perAppSupported, !permissionRequested {
            permissionRequested = true
            requestPermission()
        }
        if wasDefault != setting.isDefault {
            updateListening()
            reconcile()
        } else if #available(macOS 14.2, *) {
            (engine as? TapEngine)?.setGain(gain(setting), for: appID)
        }
    }

    private func gain(_ s: AppAudioSetting) -> Float32 { s.muted ? 0 : Float32(s.volume) }

    private var hasAdjustedApps: Bool { !settings.isEmpty }

    private func scheduleSave() {
        saveWork?.cancel()
        let snapshot = settings
        let work = DispatchWorkItem {
            if let data = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(data, forKey: AudioMixer.settingsKey)
            }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    // MARK: Listening

    /// Registers only the notifications something needs right now.
    private func updateListening() {
        let watchSystem = viewers > 0 || (hasAdjustedApps && perAppSupported)
        if watchSystem, systemListeners.isEmpty {
            let onChange: () -> Void = { MainActor.assumeIsolated { AudioMixer.shared.setNeedsReconcile() } }
            let onDevices: () -> Void = { MainActor.assumeIsolated { AudioMixer.shared.devicesChanged() } }
            systemListeners = [
                PropertyListener(.systemObject, .global(kAudioHardwarePropertyProcessObjectList), handler: onChange),
                PropertyListener(.systemObject, .global(kAudioHardwarePropertyDefaultOutputDevice), handler: onDevices),
                PropertyListener(.systemObject, .global(kAudioHardwarePropertyDevices), handler: onDevices),
            ].compactMap { $0 }
        } else if !watchSystem, !systemListeners.isEmpty {
            systemListeners.forEach { $0.cancel() }
            systemListeners = []
            syncProcessListeners([])
        }
        updateVolumeListeners()
    }

    private func updateVolumeListeners() {
        volumeListeners.forEach { $0.cancel() }
        volumeListeners = []
        guard viewers > 0, defaultOutput.isKnown else { return }
        let onVolume: () -> Void = { MainActor.assumeIsolated { AudioMixer.shared.refreshMaster() } }
        volumeListeners = OutputDevices.volumeAddresses(for: defaultOutput).compactMap {
            PropertyListener(defaultOutput, $0, handler: onVolume)
        }
    }

    /// One listener per audio process for "started/stopped playing".
    private func syncProcessListeners(_ objects: [AudioObjectID]) {
        let wanted = Set(objects)
        for (id, listener) in processListeners where !wanted.contains(id) {
            listener.cancel()
            processListeners[id] = nil
        }
        let onChange: () -> Void = { MainActor.assumeIsolated { AudioMixer.shared.setNeedsReconcile() } }
        for id in wanted where processListeners[id] == nil {
            processListeners[id] = PropertyListener(id, .global(kAudioProcessPropertyIsRunningOutput), handler: onChange)
        }
    }

    private func devicesChanged() {
        refreshDevices()
        updateVolumeListeners()
        reconcile()
    }

    private func refreshDevices() {
        let list = OutputDevices.all()
        if list != outputs { outputs = list }
        let current = OutputDevices.defaultOutput
        if current != defaultOutput { defaultOutput = current }
        refreshMaster()
    }

    private func refreshMaster() {
        let volume = OutputDevices.volume(of: defaultOutput).map(Double.init)
        let available = volume != nil && OutputDevices.canSetVolume(of: defaultOutput)
        if available != masterAvailable { masterAvailable = available }
        if let volume, abs(volume - masterVolume) > 0.001 { masterVolume = volume }
        let muted = OutputDevices.isMuted(defaultOutput) ?? false
        if muted != masterMuted { masterMuted = muted }
    }

    // MARK: Reconcile

    /// Coalesces bursts of notifications (an app starting often fires several) into one pass.
    private func setNeedsReconcile() {
        guard !reconcileQueued else { return }
        reconcileQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            MainActor.assumeIsolated {
                AudioMixer.shared.reconcileQueued = false
                AudioMixer.shared.reconcile()
            }
        }
    }

    /// Rebuilds the app list and works out which apps need a tap.
    private func reconcile() {
        guard perAppSupported else { return }
        let watching = viewers > 0 || hasAdjustedApps
        let processes = watching ? AudioProcess.all() : []
        syncProcessListeners(processes.map(\.objectID))

        // Group processes by app.
        var fresh: [String: (identity: AudioAppIdentity, objects: [AudioObjectID], playing: Bool)] = [:]
        var alive = Set<pid_t>()
        for p in processes {
            alive.insert(p.pid)
            let identity = identities[p.pid] ?? AppResolver.identity(pid: p.pid, bundleID: p.bundleID)
            identities[p.pid] = identity
            var entry = fresh[identity.key] ?? (identity: identity, objects: [], playing: false)
            entry.objects.append(p.objectID)
            entry.playing = entry.playing || p.isPlaying
            fresh[identity.key] = entry
        }
        identities = identities.filter { alive.contains($0.key) }
        groups = fresh

        let now = Date()
        for (key, group) in fresh where group.playing { lastPlaying[key] = now }

        if viewers > 0 {
            let list = fresh.values
                .filter { $0.identity.isRegularApp || $0.playing || settings[$0.identity.key] != nil }
                .map { group -> MixerApp in
                    let s = settings[group.identity.key] ?? AppAudioSetting()
                    return MixerApp(id: group.identity.key, name: group.identity.name, bundleURL: group.identity.bundleURL,
                                    isPlaying: group.playing, volume: s.volume, muted: s.muted)
                }
                .sorted { a, b in
                    if a.isPlaying != b.isPlaying { return a.isPlaying }
                    return a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
            if list != apps { apps = list }
        }

        applyTaps(now: now)
    }

    private func applyTaps(now: Date) {
        guard #available(macOS 14.2, *), let engine = engine as? TapEngine else { return }
        var requests: [TapRequest] = []
        var nextExpiry: Date?
        if permission != .denied {
            for (key, group) in groups {
                guard let setting = settings[key], !setting.isDefault else { continue }
                if !group.playing {
                    guard let last = lastPlaying[key], now.timeIntervalSince(last) < Self.idleTapTimeout else { continue }
                    let expiry = last.addingTimeInterval(Self.idleTapTimeout)
                    nextExpiry = min(nextExpiry ?? expiry, expiry)
                }
                requests.append(TapRequest(key: key, name: group.identity.name,
                                           processObjects: group.objects.sorted(), gain: gain(setting)))
            }
        }
        let output = defaultOutput.isKnown ? defaultOutput : OutputDevices.defaultOutput
        engine.apply(requests, outputUID: OutputDevices.uid(of: output))

        idleTimer?.invalidate()
        idleTimer = nil
        if let nextExpiry {
            idleTimer = Timer.scheduledTimer(withTimeInterval: max(1, nextExpiry.timeIntervalSinceNow + 0.5), repeats: false) { _ in
                MainActor.assumeIsolated { AudioMixer.shared.reconcile() }
            }
        }
    }
}
