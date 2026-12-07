import AppKit
import CoreServices
import Foundation
import ScriptingBridge

/// Apple Events to Spotify through Scripting Bridge, all on one serial queue so a slow reply
/// never blocks the UI. Scripting Bridge sends plain Apple Events (no AppleScript runtime), and
/// it builds them from Spotify's own scripting dictionary, so nothing here hard-codes event codes.
///
/// Never sends anything while Spotify is closed: any Apple Event would launch it.
final class SpotifyScripting: NSObject, SBApplicationDelegate, @unchecked Sendable {
    struct Snapshot: Sendable {
        var state: SpotifyPlayerState
        var track: SpotifyTrack?
        var position: TimeInterval?
        var shuffling: Bool?
    }

    private let queue = DispatchQueue(label: "Halcyon.spotify", qos: .userInitiated)
    private var app: SBApplication?

    /// Runs `work` on the scripting queue and returns its result to the caller.
    func run<T>(_ work: @escaping (SpotifyScripting) -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work(self)) }
        }
    }

    // MARK: Permission

    /// Whether macOS lets Halcyon send Apple Events to Spotify. With `ask`, macOS shows its
    /// one-time prompt if the user hasn't decided yet (this blocks until they do, which is why
    /// it runs on the scripting queue). Nil while Spotify isn't running.
    func access(ask: Bool) -> SpotifyControlAccess? {
        guard Spotify.isRunning else { return nil }
        let target = NSAppleEventDescriptor(bundleIdentifier: Spotify.bundleID)
        let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, Spotify.anyEvent, Spotify.anyEvent, ask)
        switch status {
        case 0: return .allowed
        case -1744: return .notAsked   // errAEEventWouldRequireUserConsent
        case -1743: return .denied     // errAEEventNotPermitted
        default: return nil            // procNotFound and friends: Spotify just quit
        }
    }

    // MARK: Reading

    /// The player's state, if Halcyon may ask for it. Never shows the permission prompt.
    func read() -> (access: SpotifyControlAccess?, snapshot: Snapshot?) {
        let permission = self.access(ask: false)
        guard permission == .allowed else { return (permission, nil) }
        return (permission, snapshot())
    }

    private func snapshot() -> Snapshot? {
        guard Spotify.isRunning, let app = application(), let rawState = get(app, "playerState") else { return nil }
        var snapshot = Snapshot(state: Spotify.state(code: rawState))
        if let current = get(app, "currentTrack") as? SBObject,
           let name = get(current, "name") as? String, !name.isEmpty {
            let artist = get(current, "artist") as? String ?? ""
            let milliseconds = (get(current, "duration") as? NSNumber)?.doubleValue ?? 0
            snapshot.track = SpotifyTrack(id: get(current, "id") as? String ?? "\(artist)|\(name)",
                                          name: name, artist: artist,
                                          album: get(current, "album") as? String ?? "",
                                          duration: milliseconds / 1000)
        }
        snapshot.position = (get(app, "playerPosition") as? NSNumber)?.doubleValue
        snapshot.shuffling = (get(app, "shuffling") as? NSNumber)?.boolValue
        return snapshot
    }

    /// The cover image URL Spotify reports for the current track, if it is still `id`.
    func artworkURL(forTrack id: String) -> URL? {
        guard Spotify.isRunning, let app = application(),
              let current = get(app, "currentTrack") as? SBObject,
              get(current, "id") as? String == id,
              let text = get(current, "artworkUrl") as? String else { return nil }
        return URL(string: text)
    }

    // MARK: Commands

    /// Asks for permission if needed, then sends the command. Returns the permission state.
    func perform(_ command: SpotifyCommand) -> SpotifyControlAccess? {
        let permission = self.access(ask: true)
        guard permission == .allowed, let app = application() else { return permission }
        switch command {
        case .playPause: call(app, "playpause")
        case .next: call(app, "nextTrack")
        case .previous: call(app, "previousTrack")
        case .shuffle(let on):
            if app.responds(to: NSSelectorFromString("setShuffling:")) {
                app.setValue(on, forKey: "shuffling")
            }
        }
        return permission
    }

    // MARK: Scripting Bridge

    private func application() -> SBApplication? {
        if let app { return app }
        guard let made = SBApplication(bundleIdentifier: Spotify.bundleID) else { return nil }
        made.delegate = self
        made.timeout = 120   // ticks of 1/60 s: give up on a reply after 2 seconds
        app = made
        return made
    }

    /// A property read. Checks the key exists first, since an unknown key would raise an
    /// Objective-C exception (for example after Spotify renames something in an update).
    private func get(_ object: SBObject, _ key: String) -> Any? {
        guard object.responds(to: NSSelectorFromString(key)) else { return nil }
        return object.value(forKey: key)
    }

    private func call(_ app: SBApplication, _ name: String) {
        let selector = NSSelectorFromString(name)
        guard app.responds(to: selector) else { return }
        _ = app.perform(selector)
    }

    /// Without a delegate a failed event (Spotify quit mid-call, permission revoked) raises an
    /// exception; returning nil makes the call return nil instead.
    func eventDidFail(_ event: UnsafePointer<AppleEvent>, withError error: any Error) -> Any? {
        nil
    }
}
