import Foundation
import Observation
import SystemMetrics

/// Claude Code usage for the Claude widget: tokens and estimated cost today, this week and
/// this month, per session and per model, plus plan limits once the status line hook is
/// connected.
///
/// Costs nothing while no widget shows it. While one does, FSEvents reports transcript
/// writes and only the new bytes are read; a 15-second tick keeps relative times fresh.
@MainActor @Observable
public final class ClaudeMonitor: Monitor {
    public static let shared = ClaudeMonitor()

    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(15))
    public private(set) var usage = ClaudeUsageSnapshot.empty
    /// The first scan has finished (until then `usage` is empty).
    public private(set) var loaded = false
    /// Set when connecting or disconnecting the status line hook failed.
    public private(set) var hookError: String?
    /// Usage from the paired PC, as last reported (nil when none is shared).
    public private(set) var remote: RemoteClaudeUsage?
    /// Add the paired PC's usage to this Mac's (on unless the person turns it off).
    public private(set) var includesRemote = UserDefaults.standard.object(forKey: ClaudeMonitor.includeRemoteKey) as? Bool ?? true
    public static let includeRemoteKey = "claude.includePairedPC"
    /// Set by the app: asks the paired PC for its usage while true. Kept out of this module
    /// so the widget doesn't depend on the link.
    @ObservationIgnored public var remoteSource: (@MainActor (Bool) -> Void)?
    @ObservationIgnored private var local = ClaudeUsageSnapshot.empty

    @ObservationIgnored private let engine = ClaudeUsageEngine(paths: .standard)

    private init() {
        schedule.onStart = { [weak self] in
            guard let self else { return }
            engine.start { [weak self] snapshot in self?.apply(snapshot) }
            remoteSource?(includesRemote)
        }
        schedule.onStop = { [weak self] in
            self?.engine.stop()
            self?.remoteSource?(false)
        }
        schedule.onTick = { [weak self] in self?.engine.refresh() }
    }

    /// Installs the status line hook that reports plan limits and session names.
    public func connectClaudeCode() {
        do {
            try ClaudeStatusHook.install(.standard)
            hookError = nil
        } catch {
            hookError = error.localizedDescription
        }
        engine.refresh(rescanStatus: true)
    }

    /// Removes the hook and restores the user's previous status line.
    public func disconnectClaudeCode() {
        do {
            try ClaudeStatusHook.uninstall(.standard)
            hookError = nil
        } catch {
            hookError = error.localizedDescription
        }
        engine.refresh(rescanStatus: true)
    }

    /// The paired PC's latest usage, or nil when it stopped sharing or disconnected.
    public func setRemote(_ usage: RemoteClaudeUsage?) {
        guard usage != remote else { return }
        remote = usage
        publish()
    }

    public func setIncludesRemote(_ on: Bool) {
        includesRemote = on
        UserDefaults.standard.set(on, forKey: Self.includeRemoteKey)
        if schedule.isActive { remoteSource?(on) }
        publish()
    }

    private func apply(_ snapshot: ClaudeUsageSnapshot) {
        loaded = true
        local = snapshot
        publish()
    }

    private func publish() {
        var merged = local
        if includesRemote, let remote { merged = merged.merging(remote) }
        if merged != usage { usage = merged }
    }
}

/// Owns the ledger, the file watching and the status files. Everything runs on `queue`.
final class ClaudeUsageEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Halcyon.claude-usage", qos: .utility)
    private let paths: ClaudePaths
    private let ledger = ClaudeUsageLedger(cutoff: Date().timeIntervalSince1970 - 31 * 86400)
    private var watcher: FSEventsWatcher?
    private var publish: (@MainActor (ClaudeUsageSnapshot) -> Void)?
    private var lastFullScan: TimeInterval = 0

    // Status line hook data.
    private var hookInstalled = false
    private var limits: ClaudePlanLimits?
    private var live: [String: ClaudeStatusHook.SessionStatus] = [:]
    private var statusStamps: [String: Date] = [:]
    // Titles of sessions started from the Claude app.
    private var appTitles: [String: String] = [:]

    init(paths: ClaudePaths) {
        self.paths = paths
    }

    func start(_ publish: @escaping @MainActor (ClaudeUsageSnapshot) -> Void) {
        queue.async { [self] in
            self.publish = publish
            fullScan()
            hookInstalled = ClaudeStatusHook.isInstalled(paths)
            readStatus()
            readAppSessions()
            emit()
            let fm = FileManager.default
            try? fm.createDirectory(at: paths.statusDir, withIntermediateDirectories: true)
            let roots = (paths.projectRoots + [paths.statusDir]).map(\.path).filter { fm.fileExists(atPath: $0) }
            watcher = FSEventsWatcher(paths: roots, latency: 1, queue: queue) { [weak self] changed in
                self?.changed(changed)
            }
        }
    }

    func stop() {
        queue.async { [self] in
            watcher?.stop()
            watcher = nil
            publish = nil   // the ledger stays, so showing the widget again is instant
        }
    }

    func refresh(rescanStatus: Bool = false) {
        queue.async { [self] in
            guard publish != nil else { return }
            if rescanStatus { hookInstalled = ClaudeStatusHook.isInstalled(paths) }
            let now = Date().timeIntervalSince1970
            if now - lastFullScan > 600 {
                // Catch files FSEvents may have coalesced away, and settings changed elsewhere.
                fullScan()
                hookInstalled = ClaudeStatusHook.isInstalled(paths)
                readAppSessions()
            }
            readStatus()
            emit()
        }
    }

    private func changed(_ changed: [String]) {
        var touched = false
        let statusPrefix = paths.statusDir.path
        for path in changed {
            if path.hasSuffix(".jsonl") {
                ledger.ingestFile(at: path)
                touched = true
            } else if path.hasPrefix(statusPrefix), path.hasSuffix(".json") {
                touched = true
            }
        }
        guard touched else { return }
        readStatus()
        emit()
    }

    private func fullScan() {
        let fm = FileManager.default
        let since = Date(timeIntervalSince1970: ledger.cutoff)
        for root in paths.projectRoots where fm.fileExists(atPath: root.path) {
            guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                             options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in walker where url.pathExtension == "jsonl" {
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, modified < since { continue }
                ledger.ingestFile(at: url.path)
            }
        }
        let now = Date().timeIntervalSince1970
        ledger.prune(now: now)
        lastFullScan = now
    }

    /// Reads status files Claude Code's status line wrote since last time.
    private func readStatus() {
        let fm = FileManager.default
        func modified(_ url: URL) -> Date? {
            (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        }
        if let stamp = modified(paths.latestStatus), stamp != statusStamps[paths.latestStatus.path],
           let data = try? Data(contentsOf: paths.latestStatus),
           let status = ClaudeStatusHook.parse(data, reportedAt: stamp) {
            statusStamps[paths.latestStatus.path] = stamp
            if let l = status.limits { limits = l }
        }
        guard let names = try? fm.contentsOfDirectory(atPath: paths.sessionStatusDir.path) else { return }
        let weekAgo = Date().addingTimeInterval(-7 * 86400)
        for name in names where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let url = paths.sessionStatusDir.appendingPathComponent(name)
            guard let stamp = modified(url) else { continue }
            if stamp < weekAgo {
                try? fm.removeItem(at: url)   // old sessions: tidy up
                continue
            }
            guard stamp != statusStamps[url.path], let data = try? Data(contentsOf: url),
                  let status = ClaudeStatusHook.parse(data, reportedAt: stamp) else { continue }
            statusStamps[url.path] = stamp
            let id = status.sessionID ?? String(name.dropLast(5))
            live[id] = status
        }
    }

    /// Best effort: titles of Claude Code sessions the Claude app started, keyed by the
    /// transcript's session id. The app's metadata format isn't documented, so this only
    /// looks for a title next to a session id it already knows.
    private func readAppSessions() {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: paths.appSessions, includingPropertiesForKeys: [.contentModificationDateKey],
                                         options: [.skipsHiddenFiles]) else { return }
        let since = Date().addingTimeInterval(-7 * 86400)
        var titles: [String: String] = [:]
        for case let url as URL in walker where url.pathExtension == "json" {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard (modified ?? .distantPast) >= since,
                  let data = try? Data(contentsOf: url), data.count < 512 * 1024,
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            let title = ["title", "name", "sessionTitle", "summary"].lazy
                .compactMap { object[$0] as? String }.first { !$0.isEmpty }
            guard let title else { continue }
            for id in Self.uuidStrings(in: object, depth: 2) { titles[id] = title }
        }
        appTitles = titles
    }

    private static func uuidStrings(in value: Any, depth: Int) -> [String] {
        if let s = value as? String { return s.count == 36 && s.filter({ $0 == "-" }).count == 4 ? [s.lowercased()] : [] }
        guard depth > 0 else { return [] }
        if let d = value as? [String: Any] { return d.values.flatMap { uuidStrings(in: $0, depth: depth - 1) } }
        if let a = value as? [Any] { return a.prefix(20).flatMap { uuidStrings(in: $0, depth: depth - 1) } }
        return []
    }

    private func emit() {
        guard let publish else { return }
        let now = Date()
        var snap = ledger.snapshot(now: now)
        snap.hookInstalled = hookInstalled
        snap.limits = limits?.current(now: now)
        for i in snap.sessions.indices {
            let id = snap.sessions[i].id
            if let title = appTitles[id.lowercased()] {
                snap.sessions[i].title = title
                snap.sessions[i].fromClaudeApp = true
            }
            if let status = live[id] {
                if let name = status.name { snap.sessions[i].title = name }
                snap.sessions[i].contextPercent = status.contextPercent
            }
        }
        let result = snap
        DispatchQueue.main.async {
            MainActor.assumeIsolated { publish(result) }
        }
    }
}
