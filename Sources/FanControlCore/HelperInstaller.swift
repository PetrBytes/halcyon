#if os(macOS)
import Foundation

/// Installs / removes the root helper (a launchd daemon).
///
/// The app bundle carries, in Contents/Resources:
///   macfancontrol-helper, com.petrbytes.macfancontrol.helper.plist,
///   install-helper.sh, uninstall-helper.sh
/// `install()` shows the standard macOS admin-password dialog (via osascript)
/// and runs install-helper.sh as root. Blocks until the dialog is answered, so
/// call it off the main thread.
public enum HelperInstaller {
    public enum InstallError: Error, LocalizedError {
        case missingResource(String)
        case cancelled
        case failed(String)
        case notResponding

        public var errorDescription: String? {
            switch self {
            case .missingResource(let r): return "The app bundle is missing \(r)."
            case .cancelled: return "Installation was cancelled."
            case .failed(let m): return "Helper installation failed: \(m)"
            case .notResponding: return "The helper was installed but is not responding."
            }
        }
    }

    /// Files exist in /Library.
    public static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: HelperProtocol.installedBinaryPath)
            && FileManager.default.fileExists(atPath: HelperProtocol.installedPlistPath)
    }

    /// Version reported by the running helper, or nil if not reachable.
    public static var runningVersion: String? { HelperClient().ping() }

    /// True if the helper is missing, not running, or an older version.
    public static var needsInstall: Bool { runningVersion != HelperProtocol.version }

    public static func install(bundle: Bundle = .main) throws {
        let helper = try resource("macfancontrol-helper", bundle)
        let plist = try resource("\(HelperProtocol.label).plist", bundle)
        let script = try resource("install-helper.sh", bundle)
        try runAsAdmin(["/bin/sh", script, helper, plist])
        // Give launchd a moment to start it.
        for _ in 0..<25 {
            if runningVersion == HelperProtocol.version { return }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw InstallError.notResponding
    }

    public static func uninstall(bundle: Bundle = .main) throws {
        let script = try resource("uninstall-helper.sh", bundle)
        try runAsAdmin(["/bin/sh", script])
    }

    private static func resource(_ name: String, _ bundle: Bundle) throws -> String {
        guard let dir = bundle.resourcePath else { throw InstallError.missingResource(name) }
        let p = (dir as NSString).appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: p) else { throw InstallError.missingResource(name) }
        return p
    }

    /// Single-quote a string for /bin/sh.
    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Escape for inside an AppleScript "..." string literal.
    static func appleScriptEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    static func runAsAdmin(_ argv: [String]) throws {
        let cmd = argv.map(shellQuote).joined(separator: " ")
        let source = "do shell script \"\(appleScriptEscape(cmd))\" with administrator privileges"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", source]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = Pipe()
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if msg.contains("-128") || msg.localizedCaseInsensitiveContains("cancel") { throw InstallError.cancelled }
            throw InstallError.failed(msg.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
#endif
