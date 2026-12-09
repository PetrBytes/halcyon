import Foundation
import SQLite3
import XCTest
@testable import Integrations

final class SpotifyTests: XCTestCase {
    func testParsesThePlaybackBroadcast() {
        let info: [AnyHashable: Any] = [
            "Player State": "Playing",
            "Track ID": "spotify:track:6rqhFgbbKwnb9MLmUQDhG6",
            "Name": "Halcyon Days", "Artist": "Calm Seas", "Album": "Kingfisher",
            "Duration": NSNumber(value: 215_000), "Playback Position": NSNumber(value: 12.5),
        ]
        let event = Spotify.Event(userInfo: info, date: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(event.state, .playing)
        XCTAssertEqual(event.track?.id, "spotify:track:6rqhFgbbKwnb9MLmUQDhG6")
        XCTAssertEqual(event.track?.name, "Halcyon Days")
        XCTAssertEqual(event.track?.artist, "Calm Seas")
        XCTAssertEqual(event.track?.duration ?? 0, 215, accuracy: 1e-9)
        XCTAssertEqual(event.position ?? -1, 12.5, accuracy: 1e-9)

        let stopped = Spotify.Event(userInfo: ["Player State": "Stopped"])
        XCTAssertEqual(stopped.state, .stopped)
        XCTAssertNil(stopped.track)
        XCTAssertEqual(Spotify.Event(userInfo: ["Player State": "Paused", "Name": "x"]).state, .paused)
    }

    func testPositionAndStateHelpers() {
        // Milliseconds from older Spotify versions become seconds.
        XCTAssertEqual(Spotify.seconds(61_000, duration: 200), 61)
        XCTAssertEqual(Spotify.seconds(61, duration: 200), 61)
        XCTAssertNil(Spotify.seconds(nil, duration: 200))
        let start = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(Spotify.elapsed(position: 10, since: start, playing: true, duration: 200,
                                       at: start.addingTimeInterval(5)), 15, accuracy: 1e-9)
        XCTAssertEqual(Spotify.elapsed(position: 10, since: start, playing: false, duration: 200,
                                       at: start.addingTimeInterval(5)), 10, accuracy: 1e-9)
        XCTAssertEqual(Spotify.elapsed(position: 195, since: start, playing: true, duration: 200,
                                       at: start.addingTimeInterval(60)), 200, accuracy: 1e-9)

        XCTAssertEqual(Spotify.fourCC("****"), 0x2A2A_2A2A)
        XCTAssertEqual(Spotify.state(code: NSNumber(value: Spotify.fourCC("kPSP"))), .playing)
        XCTAssertEqual(Spotify.state(code: NSNumber(value: Spotify.fourCC("kPSp"))), .paused)
        XCTAssertEqual(Spotify.state(code: NSNumber(value: Spotify.fourCC("kPSS"))), .stopped)
        XCTAssertEqual(Spotify.state(code: "playing"), .stopped)
    }

    func testArtworkURLs() throws {
        let page = try XCTUnwrap(Spotify.webURL(forURI: "spotify:track:6rqhFgbbKwnb9MLmUQDhG6"))
        XCTAssertEqual(page.absoluteString, "https://open.spotify.com/track/6rqhFgbbKwnb9MLmUQDhG6")
        XCTAssertNotNil(Spotify.webURL(forURI: "spotify:episode:0Q86acNRm6V9GYx55SXKwf"))
        XCTAssertNil(Spotify.webURL(forURI: "spotify:local:Artist:Album:Song:215"))
        XCTAssertNil(Spotify.webURL(forURI: "spotify:ad:000000012c603a6600000020316a17a1"))
        XCTAssertNil(Spotify.webURL(forURI: "spotify:track:../../evil"))

        let oEmbed = try XCTUnwrap(Spotify.oEmbedURL(forPage: page))
        XCTAssertEqual(oEmbed.host, "open.spotify.com")
        XCTAssertEqual(oEmbed.path, "/oembed")
        XCTAssertTrue(oEmbed.query?.contains("url=https") == true)

        XCTAssertTrue(Spotify.isImageHost(URL(string: "https://i.scdn.co/image/ab67616d00001e02")!))
        XCTAssertTrue(Spotify.isImageHost(URL(string: "https://image-cdn-ak.spotifycdn.com/image/ab67")!))
        XCTAssertFalse(Spotify.isImageHost(URL(string: "http://i.scdn.co/image/ab67")!))
        XCTAssertFalse(Spotify.isImageHost(URL(string: "https://scdn.co.example.com/x.jpg")!))
    }
}

final class DiscordTests: XCTestCase {
    func testReadsTheDockBadge() {
        XCTAssertEqual(Discord.statusLabel(in: #""StatusLabel"={ "label"="3" }"#), "3")
        XCTAssertEqual(Discord.statusLabel(in: #""StatusLabel"={ "label"="•" }"#), "•")
        XCTAssertNil(Discord.statusLabel(in: #""StatusLabel"={ "label"="" }"#))
        XCTAssertNil(Discord.statusLabel(in: ""))
        XCTAssertEqual(Discord.statusLabel(in: #""StatusLabel" = { "label" = "11" }"#), "11")
        XCTAssertEqual(Discord.asn(in: #"ASN:0x0-0x1d01d: "Discord""#), "ASN:0x0-0x1d01d:")
        XCTAssertNil(Discord.asn(in: ""))
    }

    func testNoticesUnreadMessagesWithoutPreviews() {
        let rise = Date(timeIntervalSinceReferenceDate: 1_000_000)
        // Nothing new, or too soon to tell.
        XCTAssertFalse(Discord.previewsMissing(since: nil, newestPreview: nil, now: rise))
        XCTAssertFalse(Discord.previewsMissing(since: rise, newestPreview: nil, now: rise.addingTimeInterval(3)))
        // A notification landed around the time the count went up.
        XCTAssertFalse(Discord.previewsMissing(since: rise, newestPreview: rise.addingTimeInterval(-3),
                                               now: rise.addingTimeInterval(30)))
        // The count went up and no notification came (Do Not Disturb).
        XCTAssertTrue(Discord.previewsMissing(since: rise, newestPreview: nil, now: rise.addingTimeInterval(10)))
        XCTAssertTrue(Discord.previewsMissing(since: rise, newestPreview: rise.addingTimeInterval(-3600),
                                              now: rise.addingTimeInterval(10)))
    }

    func testSplitsNotificationTitles() {
        let dm = DiscordNotifications.sender(fromTitle: "wumpus", subtitle: "")
        XCTAssertEqual(dm.sender, "wumpus")
        XCTAssertNil(dm.place)
        XCTAssertTrue(dm.isDirect)

        let server = DiscordNotifications.sender(fromTitle: "wumpus (#general, Halcyon Fans)", subtitle: "")
        XCTAssertEqual(server.sender, "wumpus")
        XCTAssertEqual(server.place, "#general, Halcyon Fans")
        XCTAssertFalse(server.isDirect)

        let group = DiscordNotifications.sender(fromTitle: "wumpus (Weekend plans)", subtitle: "")
        XCTAssertEqual(group.sender, "wumpus")
        XCTAssertEqual(group.place, "Weekend plans")
        XCTAssertTrue(group.isDirect)

        let nested = DiscordNotifications.sender(fromTitle: "Bob (he/him) (#help, Swift)", subtitle: "")
        XCTAssertEqual(nested.sender, "Bob (he/him)")
        XCTAssertEqual(nested.place, "#help, Swift")
    }

    func testReadsDiscordNotificationsFromTheDatabase() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("halcyon-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("db").path

        // The same tables and columns as macOS's notification database (only the ones used).
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        for sql in [
            "CREATE TABLE app (app_id INTEGER PRIMARY KEY, identifier VARCHAR)",
            "CREATE TABLE record (rec_id INTEGER PRIMARY KEY, app_id INTEGER, data BLOB, delivered_date REAL, presented Bool)",
            "INSERT INTO app VALUES (1, 'com.hnc.discord'), (2, 'com.apple.mail')",
        ] {
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, sql)
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func insert(app: Int32, title: String, body: String, date: Double) throws {
            let plist: [String: Any] = ["app": "com.hnc.Discord", "req": ["titl": title, "body": body]]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
            var statement: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO record (app_id, data, delivered_date, presented) VALUES (?, ?, ?, 1)",
                                              -1, &statement, nil), SQLITE_OK)
            sqlite3_bind_int(statement, 1, app)
            _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), transient) }
            sqlite3_bind_double(statement, 3, date)
            XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
            sqlite3_finalize(statement)
        }
        let now = Date().timeIntervalSinceReferenceDate
        try insert(app: 1, title: "wumpus", body: "are you around?", date: now - 60)
        try insert(app: 2, title: "Mail", body: "not from Discord", date: now - 30)
        try insert(app: 1, title: "clyde (#general, Halcyon)", body: "hello all", date: now - 10)
        sqlite3_close(db)

        let messages = try XCTUnwrap(DiscordNotifications.query(path: path, limit: 10))
        XCTAssertEqual(messages.map(\.text), ["hello all", "are you around?"])
        XCTAssertEqual(messages.map(\.sender), ["clyde", "wumpus"])
        XCTAssertEqual(messages.map(\.isDirect), [false, true])
        XCTAssertEqual(messages[1].date.timeIntervalSinceReferenceDate, now - 60, accuracy: 0.001)
        XCTAssertNil(DiscordNotifications.query(path: folder.appendingPathComponent("missing").path, limit: 10))
    }
}
