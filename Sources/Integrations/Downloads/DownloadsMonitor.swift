import AppKit
import Foundation
import HUDKit
import Observation
import SystemMetrics

/// A download in progress.
public struct ActiveDownload: Identifiable, Equatable, Sendable {
    /// Path of the partial file.
    public let id: String
    public var name: String
    public var completed: Int64
    /// Nil while the browser hasn't said how big the file is.
    public var total: Int64?
    public var bytesPerSecond: Double?
    public var secondsLeft: TimeInterval?

    public var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(completed) / Double(total))
    }
}

/// A finished item in the Downloads folder.
public struct RecentDownload: Identifiable, Equatable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public var name: String
    public var size: Int64?
    public var added: Date
    /// The site it came from, e.g. "github.com".
    public var source: String?
    public var isFolder: Bool
}

/// Downloads for the Downloads widget: live progress from any browser that publishes file
/// progress (Safari, Chrome, Arc, Edge, Brave, Firefox; the same progress Finder and the Dock
/// show), plus the newest files in ~/Downloads.
///
/// Nothing runs while no widget shows it. While one does, the folder is watched (no polling)
/// and the one-second tick only does work while something is downloading. The first use
/// triggers macOS's one-time Downloads folder prompt.
@MainActor @Observable
public final class DownloadsMonitor: Monitor {
    public static let shared = DownloadsMonitor()

    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(1))
    public private(set) var active: [ActiveDownload] = []
    public private(set) var recent: [RecentDownload] = []
    /// macOS denied access to the Downloads folder.
    public private(set) var accessDenied = false
    @ObservationIgnored public let folder: URL
    /// How many recent files to list.
    @ObservationIgnored public var recentLimit = 5 {
        didSet { if recentLimit != oldValue { scheduleListing() } }
    }

    @ObservationIgnored private var subscriber: Any?
    @ObservationIgnored private var progresses: [ObjectIdentifier: Progress] = [:]
    @ObservationIgnored private var partials: [URL] = []
    @ObservationIgnored private var samples: [String: (bytes: Int64, time: TimeInterval)] = [:]
    @ObservationIgnored private var speeds: [String: Double] = [:]
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var listingQueued = false
    @ObservationIgnored private let icons = NSCache<NSString, NSImage>()

    private init() {
        folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        icons.countLimit = 64
        schedule.onStart = { [weak self] in self?.startWatching() }
        schedule.onStop = { [weak self] in self?.stopWatching() }
        schedule.onTick = { [weak self] in self?.tick() }
    }

    // MARK: Actions

    public func open(_ url: URL) { NSWorkspace.shared.open(url) }
    public func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    public func openFolder() { NSWorkspace.shared.open(folder) }
    public func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
            NSWorkspace.shared.open(url)
        }
    }

    public func icon(for url: URL) -> NSImage {
        let key = url.path as NSString
        if let cached = icons.object(forKey: key) { return cached }
        // A bitmap: the system's icon asks the icon service for pixels on every redraw.
        let image = NSWorkspace.shared.icon(forFile: url.path).bitmap(points: 32)
        icons.setObject(image, forKey: key)
        return image
    }

    // MARK: Watching

    private func startWatching() {
        subscriber = Progress.addSubscriber(forFileURL: folder) { [weak self] progress in
            let id = ObjectIdentifier(progress)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.progresses[id] = progress
                    self?.sample()
                }
            }
            return {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.progresses[id] = nil
                        self?.sample()
                        self?.scheduleListing()
                    }
                }
            }
        }
        let fd = Darwin.open(folder.path, O_EVTONLY)   // `open` alone would be the method above
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                                                                   eventMask: [.write, .rename, .delete, .link],
                                                                   queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.scheduleListing() }
            }
            source.setCancelHandler { Darwin.close(fd) }
            source.resume()
            watcher = source
        }
        scheduleListing(after: 0)
    }

    private func stopWatching() {
        if let subscriber { Progress.removeSubscriber(subscriber) }
        subscriber = nil
        watcher?.cancel()
        watcher = nil
        progresses.removeAll()
        samples.removeAll()
        speeds.removeAll()
        partials.removeAll()
        if !active.isEmpty { active = [] }
    }

    private func tick() {
        if !progresses.isEmpty || !partials.isEmpty || !active.isEmpty { sample() }
    }

    private func scheduleListing(after delay: Double = 0.4) {
        guard schedule.isActive, !listingQueued else { return }
        listingQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.listingQueued = false
                Task { await self.list() }
            }
        }
    }

    private func list() async {
        let folder = self.folder, limit = recentLimit
        let listing = await MetricsQueue.run { DownloadsFolder.read(folder, limit: limit) }
        guard schedule.isActive else { return }
        switch listing {
        case .denied:
            accessDenied = true
            recent = []
            partials = []
        case let .ok(files, partialFiles):
            if accessDenied { accessDenied = false }
            if files != recent { recent = files }
            partials = partialFiles
        }
        sample()
    }

    // MARK: Progress

    private func sample() {
        let now = ProcessInfo.processInfo.systemUptime
        var items: [ActiveDownload] = []
        var tracked = Set<String>()
        for progress in progresses.values where !progress.isFinished && !progress.isCancelled {
            guard let url = progress.fileURL else { continue }
            tracked.insert(url.path)
            let total = progress.totalUnitCount > 0 ? progress.totalUnitCount : nil
            let done = max(0, progress.completedUnitCount)
            let speed = progress.throughput.map(Double.init) ?? measure(url.path, done, now)
            var left = progress.estimatedTimeRemaining
            if left == nil, let total, let speed, speed > 1 { left = Double(total - done) / speed }
            items.append(ActiveDownload(id: url.path, name: DownloadsFolder.finalName(url), completed: done,
                                        total: total, bytesPerSecond: speed, secondsLeft: left))
        }
        // Partial files no browser published progress for: show their size as it grows.
        for url in partials where !tracked.contains(url.path) {
            let (done, total) = DownloadsFolder.partialProgress(url)
            let speed = measure(url.path, done, now)
            var left: TimeInterval?
            if let total, let speed, speed > 1 { left = Double(total - done) / speed }
            items.append(ActiveDownload(id: url.path, name: DownloadsFolder.finalName(url), completed: done,
                                        total: total, bytesPerSecond: speed, secondsLeft: left))
        }
        items.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let live = Set(items.map(\.id))
        samples = samples.filter { live.contains($0.key) }
        speeds = speeds.filter { live.contains($0.key) }
        if items != active { active = items }
    }

    /// Smoothed bytes per second from successive samples.
    private func measure(_ key: String, _ bytes: Int64, _ now: TimeInterval) -> Double? {
        guard let last = samples[key] else {
            samples[key] = (bytes, now)
            return nil
        }
        let dt = now - last.time
        guard dt >= 0.8 else { return speeds[key] }
        let instant = max(0, Double(bytes - last.bytes) / dt)
        let smoothed = speeds[key].map { $0 * 0.6 + instant * 0.4 } ?? instant
        speeds[key] = smoothed
        samples[key] = (bytes, now)
        return smoothed
    }
}

/// Reading the Downloads folder (runs off the main thread).
enum DownloadsFolder {
    enum Listing: Sendable {
        case denied
        case ok([RecentDownload], [URL])
    }

    /// Extensions browsers give files while they download.
    static let partialExtensions: Set<String> = ["crdownload", "part", "download", "opdownload", "partial"]

    static func read(_ folder: URL, limit: Int) -> Listing {
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .creationDateKey, .fileSizeKey, .isDirectoryKey, .isPackageKey]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                               options: [.skipsHiddenFiles])
        } catch {
            let ns = error as NSError
            let denied = ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError
            return denied ? .denied : .ok([], [])
        }
        var partials: [URL] = []
        var entries: [(url: URL, date: Date, values: URLResourceValues)] = []
        let keySet = Set(keys)
        for url in urls {
            if partialExtensions.contains(url.pathExtension.lowercased()) {
                partials.append(url)
                continue
            }
            guard let values = try? url.resourceValues(forKeys: keySet) else { continue }
            entries.append((url, values.addedToDirectoryDate ?? values.creationDate ?? .distantPast, values))
        }
        entries.sort { $0.date > $1.date }
        let files = entries.prefix(max(0, limit)).map { entry -> RecentDownload in
            let folderLike = entry.values.isDirectory == true && entry.values.isPackage != true
            return RecentDownload(url: entry.url, name: entry.url.lastPathComponent,
                                  size: folderLike ? nil : entry.values.fileSize.map(Int64.init),
                                  added: entry.date, source: sourceHost(entry.url), isFolder: folderLike)
        }
        return .ok(files, partials)
    }

    /// "report.pdf.crdownload" → "report.pdf".
    static func finalName(_ url: URL) -> String {
        partialExtensions.contains(url.pathExtension.lowercased())
            ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
    }

    /// Bytes so far and total (when known) of a partial download.
    static func partialProgress(_ url: URL) -> (Int64, Int64?) {
        if url.pathExtension.lowercased() == "download" {
            // Safari keeps a bundle with the progress in its Info.plist.
            let plist = url.appendingPathComponent("Info.plist")
            if let data = try? Data(contentsOf: plist),
               let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] {
                let done = (info["DownloadEntryProgressBytesSoFar"] as? NSNumber)?.int64Value ?? 0
                let total = (info["DownloadEntryProgressTotalToLoad"] as? NSNumber)?.int64Value
                return (done, total.flatMap { $0 > 0 ? $0 : nil })
            }
            return (0, nil)
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        return (size?.int64Value ?? 0, nil)
    }

    /// The site a file was downloaded from, from the "Where from" metadata browsers attach.
    static func sourceHost(_ url: URL) -> String? {
        let name = "com.apple.metadata:kMDItemWhereFroms"
        let size = getxattr(url.path, name, nil, 0, 0, 0)
        guard size > 0, size < 65_536 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, size, 0, 0) }
        guard read > 0,
              let list = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String] else { return nil }
        // The second entry is usually the page the link was on, which reads better than a CDN.
        let candidates = list.count > 1 ? [list[1], list[0]] : list
        for candidate in candidates {
            if let host = URL(string: candidate)?.host, !host.isEmpty {
                return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            }
        }
        return nil
    }
}
