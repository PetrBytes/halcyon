import AppKit
import Foundation
import Observation
import SystemMetrics

/// The track Spotify is playing or has paused.
public struct SpotifyTrack: Equatable, Sendable {
    /// Spotify URI, e.g. "spotify:track:6rqhFgbbKwnb9MLmUQDhG6".
    public var id: String
    public var name: String
    public var artist: String
    public var album: String
    /// Length in seconds, 0 when unknown.
    public var duration: TimeInterval

    public init(id: String, name: String, artist: String, album: String, duration: TimeInterval) {
        self.id = id
        self.name = name
        self.artist = artist
        self.album = album
        self.duration = duration
    }
}

public enum SpotifyPlayerState: String, Sendable {
    case playing, paused, stopped
}

/// Whether macOS lets Halcyon control Spotify (Privacy & Security › Automation).
public enum SpotifyControlAccess: Sendable {
    /// Not known yet: Spotify wasn't open to check.
    case unknown
    /// macOS will ask the first time a control is used.
    case notAsked
    case allowed
    case denied
}

public enum SpotifyCommand: Sendable {
    case playPause, next, previous
    case shuffle(Bool)
}

/// Spotify's now playing for the Spotify widget.
///
/// Track changes come from the notification Spotify broadcasts to every app
/// (`com.spotify.client.PlaybackStateChanged`). It needs no permission and costs nothing
/// between tracks. Controls, and reading the track when the widget opens mid-song, use Apple
/// Events, which macOS asks the user to allow once (Automation). Halcyon never sends an Apple
/// Event while Spotify is closed, because that would launch it.
///
/// The broadcast listener starts the first time a widget shows Spotify and then stays, so the
/// widget already has the track whenever it opens. Everything else (watching Spotify open and
/// quit, re-syncing the position, downloading artwork) runs only while a widget is on screen.
@MainActor @Observable
public final class SpotifyMonitor: Monitor {
    public static let shared = SpotifyMonitor()

    /// Re-syncs the position every 10 seconds while playing (only if Halcyon may control Spotify).
    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(10))

    public private(set) var isRunning = false
    public private(set) var isInstalled = true
    public private(set) var state = SpotifyPlayerState.stopped
    public private(set) var track: SpotifyTrack?
    /// Seconds into the track at `positionDate`. While playing, add the time since then.
    public private(set) var position: TimeInterval = 0
    public private(set) var positionDate = Date()
    public private(set) var shuffling: Bool?
    public private(set) var artwork: NSImage?
    public private(set) var controlAccess = SpotifyControlAccess.unknown

    @ObservationIgnored private var listener: SpotifyBroadcastListener?
    @ObservationIgnored private var workspaceTokens: [NSObjectProtocol] = []
    @ObservationIgnored private var artworkTrackID: String?
    @ObservationIgnored private let scripting = SpotifyScripting()

    private init() {
        schedule.onStart = { [weak self] in self?.start() }
        schedule.onStop = { [weak self] in self?.stop() }
        schedule.onTick = { [weak self] in await self?.resync() }
    }

    /// Seconds into the track at `date`.
    public func elapsed(at date: Date = Date()) -> TimeInterval {
        Spotify.elapsed(position: position, since: positionDate, playing: state == .playing,
                        duration: track?.duration ?? 0, at: date)
    }

    // MARK: Actions

    /// Sends a playback command. The first one makes macOS ask to allow Halcyon to control Spotify.
    public func send(_ command: SpotifyCommand) {
        guard isRunning else { return }
        if case .playPause = command, controlAccess == .allowed, track != nil {
            // Feels instant; Spotify's broadcast confirms it a moment later.
            let now = Date()
            position = elapsed(at: now)
            positionDate = now
            state = state == .playing ? .paused : .playing
        }
        let scripting = self.scripting
        Task {
            let permission = await scripting.run { $0.perform(command) }
            if let permission, permission != controlAccess { controlAccess = permission }
            if permission == .allowed, case .shuffle = command { await resync(force: true) }
        }
    }

    /// Asks macOS for permission to control Spotify (the system shows its prompt once).
    public func requestControl() {
        guard isRunning else { return }
        let scripting = self.scripting
        Task {
            let permission = await scripting.run { $0.access(ask: true) }
            if let permission { controlAccess = permission }
            if permission == .allowed { await resync(force: true) }
        }
    }

    public func openSpotify() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Spotify.bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    public func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Downloads the current track's cover once. The widget calls this while album art is on.
    public func loadArtwork() async {
        guard let track, artworkTrackID != track.id else { return }
        let id = track.id
        var source: URL?
        if controlAccess == .allowed, isRunning {
            let scripting = self.scripting
            source = await scripting.run { $0.artworkURL(forTrack: id) }
        }
        if source == nil, let page = Spotify.webURL(forURI: id) {
            source = await Spotify.thumbnailURL(forPage: page)
        }
        guard let source, Spotify.isImageHost(source), !Task.isCancelled,
              let data = await Spotify.download(source, limit: 2 << 20),
              let image = NSImage(data: data), self.track?.id == id else { return }
        artwork = image
        artworkTrackID = id
    }

    // MARK: Watching

    private func start() {
        if listener == nil {
            listener = SpotifyBroadcastListener { [weak self] event in self?.apply(event) }
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let launched = name == NSWorkspace.didLaunchApplicationNotification
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == Spotify.bundleID else { return }
                MainActor.assumeIsolated { self?.runningChanged(launched) }
            }
            workspaceTokens.append(token)
        }
        isInstalled = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Spotify.bundleID) != nil
        runningChanged(Spotify.isRunning)
    }

    private func stop() {
        let center = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens { center.removeObserver(token) }
        workspaceTokens.removeAll()
    }

    private func runningChanged(_ running: Bool) {
        if running != isRunning { isRunning = running }
        if running {
            if !isInstalled { isInstalled = true }
            Task { await resync(force: true) }
        } else {
            clearTrack()
            shuffling = nil
        }
    }

    /// Nothing is playing: Spotify quit or reached the end of its queue.
    private func clearTrack() {
        if state != .stopped { state = .stopped }
        if track != nil { track = nil }
        if artwork != nil { artwork = nil }
        artworkTrackID = nil
        position = 0
        positionDate = Date()
    }

    /// Reads the player through Apple Events, if Halcyon may (never asks).
    private func resync(force: Bool = false) async {
        guard isRunning, force || state == .playing else { return }
        guard force || controlAccess == .allowed || controlAccess == .unknown else { return }
        let scripting = self.scripting
        let result = await scripting.run { $0.read() }
        if let permission = result.access, permission != controlAccess { controlAccess = permission }
        if let snapshot = result.snapshot {
            apply(state: snapshot.state, track: snapshot.track, position: snapshot.position, at: Date())
            if snapshot.shuffling != shuffling { shuffling = snapshot.shuffling }
        }
    }

    private func apply(_ event: Spotify.Event) {
        if event.state != .stopped, !isRunning { isRunning = true }
        if event.state == .stopped, event.track == nil {
            clearTrack()
        } else {
            apply(state: event.state, track: event.track, position: event.position, at: event.date)
        }
    }

    private func apply(state newState: SpotifyPlayerState, track newTrack: SpotifyTrack?,
                       position newPosition: TimeInterval?, at date: Date) {
        let changedTrack = newTrack != nil && newTrack?.id != track?.id
        // Where playback is now, worked out before the state changes.
        let fallback = changedTrack ? 0 : elapsed(at: date)
        if let newTrack, newTrack != track {
            if changedTrack {
                artwork = nil
                artworkTrackID = nil
            }
            track = newTrack
        }
        if newState != state { state = newState }
        position = Spotify.seconds(newPosition, duration: track?.duration ?? 0) ?? fallback
        positionDate = date
    }
}

/// Spotify's identifiers and the small pure helpers behind the monitor (unit tested).
enum Spotify {
    static let bundleID = "com.spotify.client"
    static let playbackChanged = Notification.Name("com.spotify.client.PlaybackStateChanged")
    /// typeWildCard ('****'): any Apple Event.
    static let anyEvent: UInt32 = fourCC("****")

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// One playback broadcast.
    struct Event: Equatable, Sendable {
        var state: SpotifyPlayerState
        var track: SpotifyTrack?
        /// Seconds, when the broadcast included it.
        var position: TimeInterval?
        var date: Date

        /// Keys: "Player State" (Playing, Paused, Stopped), "Track ID", "Name", "Artist", "Album",
        /// "Duration" (milliseconds) and "Playback Position" (seconds).
        init(userInfo: [AnyHashable: Any], date: Date = Date()) {
            func text(_ key: String) -> String? {
                guard let value = userInfo[key] as? String, !value.isEmpty else { return nil }
                return value
            }
            func number(_ key: String) -> Double? { (userInfo[key] as? NSNumber)?.doubleValue }
            self.date = date
            state = Spotify.state(named: text("Player State"))
            if let name = text("Name") {
                let artist = text("Artist") ?? ""
                track = SpotifyTrack(id: text("Track ID") ?? "\(artist)|\(name)", name: name, artist: artist,
                                     album: text("Album") ?? "", duration: (number("Duration") ?? 0) / 1000)
            }
            position = number("Playback Position")
        }
    }

    static func state(named name: String?) -> SpotifyPlayerState {
        switch (name ?? "").lowercased() {
        case "playing": return .playing
        case "paused": return .paused
        default: return .stopped
        }
    }

    /// Scripting Bridge reports the player state as a four-character code.
    static func state(code value: Any) -> SpotifyPlayerState {
        let code: UInt32
        if let number = value as? NSNumber {
            code = number.uint32Value
        } else if let descriptor = value as? NSAppleEventDescriptor {
            code = descriptor.enumCodeValue
        } else {
            return .stopped
        }
        switch code {
        case fourCC("kPSP"): return .playing
        case fourCC("kPSp"): return .paused
        default: return .stopped
        }
    }

    static func fourCC(_ text: String) -> UInt32 {
        text.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    /// A position in seconds. Some Spotify versions report milliseconds; those are converted.
    static func seconds(_ value: Double?, duration: TimeInterval) -> TimeInterval? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        if duration > 0, value > duration + 5, value / 1000 <= duration + 5 { return value / 1000 }
        return value
    }

    static func elapsed(position: TimeInterval, since: Date, playing: Bool, duration: TimeInterval,
                        at date: Date) -> TimeInterval {
        var t = position
        if playing { t += max(0, date.timeIntervalSince(since)) }
        if duration > 0 { t = min(t, duration) }
        return max(0, t)
    }

    /// "spotify:track:abc" → https://open.spotify.com/track/abc. Nil for local files and ads.
    static func webURL(forURI uri: String) -> URL? {
        let parts = uri.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "spotify", parts[1] == "track" || parts[1] == "episode",
              !parts[2].isEmpty, parts[2].allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return URL(string: "https://open.spotify.com/\(parts[1])/\(parts[2])")
    }

    /// Spotify's public oEmbed endpoint, which gives a cover image for any track page.
    static func oEmbedURL(forPage page: URL) -> URL? {
        var components = URLComponents(string: "https://open.spotify.com/oembed")
        components?.queryItems = [URLQueryItem(name: "url", value: page.absoluteString)]
        return components?.url
    }

    /// Covers only come from Spotify's own servers, over HTTPS.
    static func isImageHost(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return ["scdn.co", "spotifycdn.com", "spotify.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func thumbnailURL(forPage page: URL) async -> URL? {
        guard let url = oEmbedURL(forPage: page), let data = await download(url, limit: 64 << 10),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let thumbnail = json["thumbnail_url"] as? String else { return nil }
        return URL(string: thumbnail)
    }

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: configuration)
    }()

    static func download(_ url: URL, limit: Int) async -> Data? {
        guard url.scheme == "https", let result = try? await session.data(from: url),
              (result.1 as? HTTPURLResponse)?.statusCode == 200, result.0.count <= limit else { return nil }
        return result.0
    }
}

/// Listens to Spotify's playback broadcast. AppKit holds distributed notifications back while
/// an app is in the background, and a menu bar app almost always is, so this asks for them
/// to be delivered immediately.
final class SpotifyBroadcastListener: NSObject {
    private let handler: @MainActor (Spotify.Event) -> Void

    init(handler: @escaping @MainActor (Spotify.Event) -> Void) {
        self.handler = handler
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(playbackChanged(_:)), name: Spotify.playbackChanged, object: nil,
            suspensionBehavior: .deliverImmediately)
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func playbackChanged(_ note: Notification) {
        let event = Spotify.Event(userInfo: note.userInfo ?? [:])
        let handler = self.handler
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler(event) }
        }
    }
}
