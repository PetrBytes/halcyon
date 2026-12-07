import AppKit
import CryptoKit
import Foundation

/// Checks GitHub Releases for a newer version and installs it in place.
///
/// How an update works:
///  1. Ask the GitHub API for the latest release and compare its tag with our version.
///  2. Download the release's .zip and SHA256SUMS.txt into ~/Library/Caches/<bundle id>/Updates.
///  3. Check the zip's SHA-256, unzip it, clear the quarantine flag, check the code signature
///     and bundle id.
///  4. Hand off to a tiny shell script that waits for this app to quit (which returns the
///     fans to automatic), swaps the bundle, relaunches it and deletes the download.
///
/// No HTTP cache is kept (ephemeral URLSession) and leftover downloads are deleted at launch.
@MainActor
final class Updater: ObservableObject {
    static let repo = "PetrBytes/mac-fan-control"
    static let autoCheckKey = "checkForUpdatesAutomatically"
    static let lastCheckKey = "lastUpdateCheck"

    struct Release: Equatable, Sendable {
        let version: String
        let pageURL: URL
        let zipURL: URL
        let sumsURL: URL?
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case installing(String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral   // nothing written to disk
        c.timeoutIntervalForRequest = 20
        c.httpAdditionalHeaders = ["Accept": "application/vnd.github+json", "User-Agent": "MacFanControl-Updater"]
        return URLSession(configuration: c)
    }()

    nonisolated static var updatesDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let id = Bundle.main.bundleIdentifier ?? "com.petrbytes.macfancontrol"
        return caches.appendingPathComponent(id).appendingPathComponent("Updates")
    }

    // MARK: Housekeeping

    /// Deletes old update downloads and any HTTP cache. Called at every launch, so the
    /// first launch after an update also cleans up after it.
    static func cleanUpCaches() {
        let fm = FileManager.default
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let id = Bundle.main.bundleIdentifier ?? "com.petrbytes.macfancontrol"
        // Our whole cache folder is disposable: update downloads, URLCache, WebKit leftovers.
        try? fm.removeItem(at: caches.appendingPathComponent(id))
        URLCache.shared.removeAllCachedResponses()
        // Saved window/state files are rebuilt by macOS as needed.
        let saved = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Saved Application State/\(id).savedState")
        try? fm.removeItem(at: saved)
    }

    // MARK: Checking

    var automaticChecks: Bool {
        UserDefaults.standard.object(forKey: Self.autoCheckKey) as? Bool ?? true
    }

    /// Checks at most once a day, if automatic checks are on.
    func checkIfDue() {
        guard automaticChecks else { return }
        let last = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 24 * 3600 else { return }
        check()
    }

    func check() {
        if case .checking = state { return }
        if case .installing = state { return }
        state = .checking
        Task {
            do {
                let release = try await fetchLatest()
                UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
                if let release, Self.isNewer(release.version, than: currentVersion) {
                    state = .available(release)
                } else {
                    state = .upToDate
                }
            } catch {
                state = .failed("Couldn't check for updates: \(error.localizedDescription)")
            }
        }
    }

    private struct APIRelease: Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        let tag_name: String
        let html_url: URL
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    private func fetchLatest() async throws -> Release? {
        let url = URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!
        let (data, response) = try await session.data(from: url)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { throw UpdateError("no public releases found on GitHub") }
        guard code == 200 else { throw UpdateError("GitHub answered \(code)") }
        let r = try JSONDecoder().decode(APIRelease.self, from: data)
        guard !r.draft, !r.prerelease,
              let zip = r.assets.first(where: { $0.name.hasPrefix("MacFanControl-") && $0.name.hasSuffix(".zip") })
        else { return nil }
        let sums = r.assets.first { $0.name == "SHA256SUMS.txt" }
        let version = r.tag_name.hasPrefix("v") ? String(r.tag_name.dropFirst()) : r.tag_name
        return Release(version: version, pageURL: r.html_url, zipURL: zip.browser_download_url,
                       sumsURL: sums?.browser_download_url)
    }

    /// Numeric compare of "x.y.z" (anything after "-" is ignored).
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.split(separator: "-").first.map { $0.split(separator: ".").map { Int($0) ?? 0 } } ?? []
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    // MARK: Installing

    func install(_ release: Release) {
        if case .installing = state { return }
        state = .installing("Downloading \(release.version)…")
        Task {
            do {
                let newApp = try await download(release)
                state = .installing("Installing…")
                try replaceAndRelaunch(with: newApp)
            } catch {
                state = .failed("Update failed: \(error.localizedDescription)")
            }
        }
    }

    /// Runs off the main thread (unzipping and signature checks take a moment).
    private nonisolated func download(_ release: Release) async throws -> URL {
        let fm = FileManager.default
        let dir = Self.updatesDirectory.appendingPathComponent(release.version)
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        guard let sumsURL = release.sumsURL else { throw UpdateError("the release has no checksum file") }
        let (sumsData, _) = try await session.data(from: sumsURL)
        let (tmpZip, _) = try await session.download(from: release.zipURL)
        let zip = dir.appendingPathComponent(release.zipURL.lastPathComponent)
        try fm.moveItem(at: tmpZip, to: zip)

        // Verify the checksum published with the release.
        let expected = String(decoding: sumsData, as: UTF8.self).split(separator: "\n")
            .first { $0.hasSuffix(release.zipURL.lastPathComponent) }?
            .split(separator: " ").first.map(String.init)?.lowercased()
        let actual = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
        guard let expected, expected == actual else { throw UpdateError("checksum mismatch") }

        let unpacked = dir.appendingPathComponent("unpacked")
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
        try? fm.removeItem(at: zip)
        let app = unpacked.appendingPathComponent("MacFanControl.app")
        guard fm.fileExists(atPath: app.path) else { throw UpdateError("the download has no app inside") }
        // Files downloaded by the app itself aren't quarantined, but clear it to be sure.
        _ = try? run("/usr/bin/xattr", ["-cr", app.path])
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        guard Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier else {
            throw UpdateError("the download is a different app")
        }
        return app
    }

    private func replaceAndRelaunch(with newApp: URL) throws {
        let current = Bundle.main.bundleURL
        let parent = current.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw UpdateError("can't write to \(parent.path). Download the update from the releases page instead.")
        }
        let script = """
        while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do /bin/sleep 0.2; done
        /bin/rm -rf "$1" && /usr/bin/ditto "$2" "$1" && /usr/bin/xattr -cr "$1"
        /usr/bin/open "$1"
        /bin/rm -rf "$3"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh", current.path, newApp.path, Self.updatesDirectory.path]
        try p.run()   // keeps running after we quit
        NSApp.terminate(nil)   // AppDelegate returns every fan to automatic on the way out
    }

    @discardableResult
    private nonisolated func run(_ tool: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw UpdateError("\((tool as NSString).lastPathComponent) failed (\(p.terminationStatus))")
        }
        return p.terminationStatus
    }

    struct UpdateError: LocalizedError {
        let message: String
        init(_ m: String) { message = m }
        var errorDescription: String? { message }
    }
}
