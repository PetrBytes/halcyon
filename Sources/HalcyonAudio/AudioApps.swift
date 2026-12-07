import AppKit
import CoreAudio
import Darwin
import Foundation

/// One process that Core Audio knows about (anything that has opened audio I/O).
struct AudioProcess: Equatable {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String?
    let isPlaying: Bool

    /// Every audio process except this app's own.
    static func all() -> [AudioProcess] {
        let me = getpid()
        return AudioObjectID.systemObject.objects(.global(kAudioHardwarePropertyProcessObjectList)).compactMap { id in
            let pid = id.get(.global(kAudioProcessPropertyPID), pid_t(-1))
            guard pid > 0, pid != me else { return nil }
            return AudioProcess(
                objectID: id, pid: pid,
                bundleID: id.string(.global(kAudioProcessPropertyBundleID)),
                isPlaying: id.get(.global(kAudioProcessPropertyIsRunningOutput), UInt32(0)) != 0)
        }
    }
}

/// The app a process belongs to. Browsers and many other apps play sound from helper
/// processes (Chrome's renderer, Safari's WebKit GPU process, Electron helpers), so the
/// mixer groups processes by the app the user actually knows.
struct AudioAppIdentity: Hashable {
    /// Stable key for saved settings: bundle ID when there is one, else the bundle or executable path.
    let key: String
    let name: String
    let bundleURL: URL?
    /// A regular app with a Dock icon (as opposed to a daemon or agent).
    let isRegularApp: Bool
}

enum AppResolver {
    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t

    /// `responsibility_get_pid_responsible_for_pid` (libSystem) maps an XPC helper such as
    /// WebKit's GPU process to the app it works for. It is private API, so it is looked up
    /// at runtime and the mixer falls back to bundle paths when it's missing.
    private static let responsibleFn: ResponsibleFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(sym, to: ResponsibleFn.self)
    }()

    static func identity(pid: pid_t, bundleID: String?) -> AudioAppIdentity {
        var target = pid
        if let fn = responsibleFn {
            let r = fn(pid)
            if r > 0 { target = r }
        }
        // The responsible app, or the process itself.
        let app = NSRunningApplication(processIdentifier: target) ?? NSRunningApplication(processIdentifier: pid)
        if let url = app?.bundleURL ?? app?.executableURL, let outer = outermostAppBundle(url) {
            let bundle = Bundle(url: outer)
            let id = bundle?.bundleIdentifier
            let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? outer.deletingPathExtension().lastPathComponent
            let regular = NSRunningApplication.runningApplications(withBundleIdentifier: id ?? "")
                .contains { $0.activationPolicy == .regular } || app?.activationPolicy == .regular
            return AudioAppIdentity(key: id ?? outer.path, name: name, bundleURL: outer, isRegularApp: regular)
        }
        if let app, let name = app.localizedName {
            return AudioAppIdentity(key: app.bundleIdentifier ?? bundleID ?? name, name: name,
                                    bundleURL: app.bundleURL, isRegularApp: app.activationPolicy == .regular)
        }
        let name = processName(pid) ?? bundleID ?? "PID \(pid)"
        return AudioAppIdentity(key: bundleID ?? name, name: friendlyName(name, bundleID: bundleID),
                                bundleURL: nil, isRegularApp: false)
    }

    /// `/Applications/Google Chrome.app/Contents/Frameworks/…/Google Chrome Helper.app` →
    /// `/Applications/Google Chrome.app`.
    static func outermostAppBundle(_ url: URL) -> URL? {
        var result = URL(fileURLWithPath: "/")
        for component in url.standardizedFileURL.pathComponents.dropFirst() {
            result.appendPathComponent(component)
            if component.hasSuffix(".app") { return result }
        }
        return nil
    }

    private static func processName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        let n = proc_name(pid, &buffer, UInt32(buffer.count))
        return n > 0 ? String(cString: buffer) : nil
    }

    private static func friendlyName(_ name: String, bundleID: String?) -> String {
        if let bundleID, bundleID.hasPrefix("com.apple.") {
            if bundleID.contains("SystemSoundServer") || name.contains("SystemSoundServer") { return "System Sounds" }
            if bundleID.contains("WebKit") { return "Web Content" }
        }
        return name
    }
}
