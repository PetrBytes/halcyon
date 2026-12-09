import AppKit
import Foundation
import Observation
import SystemMetrics

/// Discord's unread badge for the Discord widget.
///
/// Discord doesn't let other apps read your messages, and using your account from another app
/// breaks its rules, so this only reads what macOS already shows: the badge on Discord's Dock
/// icon. LaunchServices keeps that label for every app, and `lsappinfo` reads it without any
/// permission. Samples every 4 seconds while a widget shows it, and not at all otherwise.
@MainActor @Observable
public final class DiscordMonitor: Monitor {
    public static let shared = DiscordMonitor()

    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(4))
    public private(set) var isRunning = false
    public private(set) var isInstalled = true
    /// The Dock badge: "3", "•" (unread without a count), or nil when there's none.
    public private(set) var badge: String?

    /// The number on the badge, when it has one.
    public var unreadCount: Int? { badge.flatMap { Int($0) } }
    /// New unread messages came in but Discord sent no notification for them, which is what
    /// Do Not Disturb (or Discord's notifications turned off) looks like from outside.
    public private(set) var previewsSilenced = false

    /// When the unread count last went up while the widget was showing.
    @ObservationIgnored private var lastRise: Date?
    /// False until the first sample, so a count that was already there doesn't count as new.
    @ObservationIgnored private var hasBaseline = false

    private init() {
        schedule.onStart = { [weak self] in
            self?.isInstalled = Discord.installedBundleID() != nil
            self?.hasBaseline = false
            self?.lastRise = nil
        }
        schedule.onTick = { [weak self] in await self?.refresh() }
    }

    /// Opens Discord on your direct messages.
    public func openDiscord() {
        if let url = URL(string: "discord://-/channels/@me"), NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url)
        } else if let id = Discord.installedBundleID(),
                  let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        }
    }

    private func refresh() async {
        let running = Discord.runningBundleID()
        if (running != nil) != isRunning { isRunning = running != nil }
        guard let running else {
            if badge != nil { badge = nil }
            noteCount(nil)
            return
        }
        let label = await MetricsQueue.run { Discord.badge(bundleID: running) }
        guard schedule.isActive else { return }
        if label != badge { badge = label }
        noteCount(unreadCount)
    }

    private func noteCount(_ count: Int?) {
        let now = Date()
        let previous = hasBaseline ? lastCount : count
        hasBaseline = true
        lastCount = count
        if (count ?? 0) == 0 {
            lastRise = nil
        } else if (count ?? 0) > (previous ?? 0) {
            lastRise = now
        }
        // Only judged while previews are being read; otherwise there's nothing to compare with.
        let notifications = DiscordNotificationsMonitor.shared
        let silenced = notifications.previewAccess == .granted
            && Discord.previewsMissing(since: lastRise, newestPreview: notifications.messages.first?.date, now: now)
        if silenced != previewsSilenced { previewsSilenced = silenced }
    }

    @ObservationIgnored private var lastCount: Int?
}

/// A Discord notification macOS delivered.
public struct DiscordMessage: Identifiable, Equatable, Sendable {
    /// Row id in macOS's notification database.
    public let id: Int64
    /// Who wrote it.
    public var sender: String
    /// "#general, Server" for server messages, the group's name for group DMs, nil for DMs.
    public var place: String?
    public var text: String
    public var date: Date
    /// A direct or group message rather than a server message.
    public var isDirect: Bool
}

/// Whether Halcyon can read the notifications macOS delivered.
public enum NotificationPreviewAccess: Sendable {
    case unknown
    case granted
    /// macOS 15 and later keep notifications private unless the app has Full Disk Access.
    case needsFullDiskAccess
    case unavailable
}

/// Previews of new Discord messages, read from the notifications Discord already shows.
///
/// macOS keeps delivered notifications in a small database. Reading it needs Full Disk Access
/// on macOS 15 and later. It only holds what Discord chose to notify about (DMs and mentions,
/// by default), and only until the notification is cleared. The database is watched (no
/// polling) while a widget shows previews, and left alone otherwise.
@MainActor @Observable
public final class DiscordNotificationsMonitor: Monitor {
    public static let shared = DiscordNotificationsMonitor()

    /// A slow fallback; changes to the database trigger a read straight away.
    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(30))
    /// Newest first.
    public private(set) var messages: [DiscordMessage] = []
    public private(set) var previewAccess = NotificationPreviewAccess.unknown

    @ObservationIgnored private var watcher: FSEventsWatcher?
    @ObservationIgnored private let watchQueue = DispatchQueue(label: "Halcyon.discord-notifications", qos: .utility)

    private init() {
        schedule.onTick = { [weak self] in await self?.refresh() }
        schedule.onStop = { [weak self] in
            self?.watcher?.stop()
            self?.watcher = nil
        }
        // Coming back from System Settings after turning on Full Disk Access: check again
        // straight away instead of at the next 30 s tick.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.schedule.isActive, self.previewAccess != .granted else { return }
                self.schedule.sampleNow()
            }
        }
    }

    /// Discord's page in System Settings › Notifications, where its banners and sounds can be
    /// turned off while notifications still reach Notification Center (and Halcyon).
    public func openDiscordNotificationSettings() {
        let id = Discord.installedBundleID() ?? Discord.bundleIDs[0]
        let urls = ["x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)",
                    "x-apple.systempreferences:com.apple.preference.notifications"]
        for string in urls {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
    }

    public func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    private func refresh() async {
        let result = await MetricsQueue.run { DiscordNotifications.read(limit: 40) }
        guard schedule.isActive else { return }
        switch result {
        case .ok(let fresh):
            if previewAccess != .granted { previewAccess = .granted }
            if fresh != messages { messages = fresh }
            startWatching()
        case .denied:
            if previewAccess != .needsFullDiskAccess { previewAccess = .needsFullDiskAccess }
            if !messages.isEmpty { messages = [] }
        case .unavailable:
            if previewAccess != .unavailable { previewAccess = .unavailable }
            if !messages.isEmpty { messages = [] }
        }
    }

    private func startWatching() {
        guard watcher == nil, let folder = DiscordNotifications.databaseURL?.deletingLastPathComponent() else { return }
        watcher = FSEventsWatcher(paths: [folder.path], latency: 1, queue: watchQueue) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.schedule.sampleNow() }
            }
        }
    }
}

/// Discord's identifiers and the badge reader (unit tested).
enum Discord {
    /// Stable, PTB and Canary.
    static let bundleIDs = ["com.hnc.Discord", "com.hnc.DiscordPTB", "com.hnc.DiscordCanary"]

    /// Whether unread messages that arrived at `rise` came with no notification. Waits a few
    /// seconds for the notification to land, and allows for the badge being read every 4 s.
    static func previewsMissing(since rise: Date?, newestPreview: Date?, now: Date) -> Bool {
        guard let rise, now.timeIntervalSince(rise) >= 8 else { return false }
        guard let newestPreview else { return true }
        return newestPreview < rise.addingTimeInterval(-20)
    }

    static func runningBundleID() -> String? {
        bundleIDs.first { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
    }

    static func installedBundleID() -> String? {
        bundleIDs.first { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
    }

    /// The app's Dock badge, read from LaunchServices with `lsappinfo` (no permission needed).
    ///
    /// `lsappinfo info` wants the app's ASN or its name, not a bundle id, so the ASN comes from
    /// `lsappinfo find bundleid=…` first; the app's name is the fallback.
    static func badge(bundleID: String) -> String? {
        var specifiers: [String] = []
        if let asn = asn(in: run(["find", "bundleid=\(bundleID)"])) { specifiers.append(asn) }
        if let name = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName {
            specifiers.append(name)
        }
        specifiers.append(bundleID)
        for specifier in specifiers {
            let output = run(["info", "-only", "StatusLabel", specifier])
            if output.contains("StatusLabel") { return statusLabel(in: output) }
        }
        return nil
    }

    private static func run(_ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lsappinfo")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// `ASN:0x0-0x1d01d:` → "ASN:0x0-0x1d01d:" (the first one `lsappinfo find` lists).
    static func asn(in output: String) -> String? {
        guard let start = output.range(of: "ASN:0x") else { return nil }
        let rest = output[start.lowerBound...]
        let token = rest.prefix { !$0.isWhitespace && $0 != "," && $0 != "\"" }
        return token.count > 6 ? String(token) : nil
    }

    /// `"StatusLabel"={ "label"="3" }` → "3". Nil when there's no badge.
    static func statusLabel(in output: String) -> String? {
        guard let match = output.firstMatch(of: #/"label"\s*=\s*"([^"]*)"/#) else { return nil }
        let label = String(match.1).trimmingCharacters(in: .whitespaces)
        return label.isEmpty ? nil : label
    }
}
