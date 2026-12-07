import Darwin
import Foundation
import SQLite3

/// Reads Discord's notifications from the database macOS keeps of delivered notifications.
/// Read-only, and only the few columns the widget needs. Runs off the main thread.
enum DiscordNotifications {
    enum ReadResult: Sendable {
        case ok([DiscordMessage])
        /// macOS refused to open the database: Halcyon needs Full Disk Access.
        case denied
        case unavailable
    }

    /// macOS 15 and later: a group container that needs Full Disk Access. Before that, the
    /// per-user folder `getconf DARWIN_USER_DIR` names.
    static var databaseURL: URL? {
        if #available(macOS 15, *) {
            return FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db")
        }
        let size = 1024
        var buffer = [CChar](repeating: 0, count: size)
        let length = confstr(65537 /* _CS_DARWIN_USER_DIR */, &buffer, size)
        guard length > 0, length <= size else { return nil }
        let folder = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return URL(fileURLWithPath: folder, isDirectory: true)
            .appendingPathComponent("com.apple.notificationcenter/db2/db")
    }

    static func read(limit: Int) -> ReadResult {
        guard let path = databaseURL?.path else { return .unavailable }
        // Check access first, so a refusal is told apart from a database that isn't there.
        let fd = Darwin.open(path, O_RDONLY)
        if fd < 0 { return errno == ENOENT || errno == ENOTDIR ? .unavailable : .denied }
        Darwin.close(fd)
        guard let messages = query(path: path, limit: limit) else { return .denied }
        return .ok(messages)
    }

    /// The newest Discord notifications in the database at `path`, newest first.
    static func query(path: String, limit: Int) -> [DiscordMessage]? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = handle else {
            sqlite3_close(handle)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 250)
        // Discord (and its PTB and Canary builds); the identifier's case differs between macOS versions.
        let sql = """
            SELECT r.rowid, r.data, r.delivered_date FROM record r JOIN app a ON a.app_id = r.app_id
            WHERE a.identifier LIKE 'com.hnc.discord%' ORDER BY r.delivered_date DESC LIMIT ?
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let stmt = statement else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(max(1, limit)))
        var out: [DiscordMessage] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let blob = sqlite3_column_blob(stmt, 1) else { continue }
            let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 1)))
            let date = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(stmt, 2))
            if let parsed = message(id: sqlite3_column_int64(stmt, 0), plist: data, date: date) {
                out.append(parsed)
            }
        }
        return out
    }

    /// One record's `data`: a property list whose "req" holds the title ("titl"), subtitle
    /// ("subt") and text ("body").
    static func message(id: Int64, plist data: Data, date: Date) -> DiscordMessage? {
        guard let root = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let request = root["req"] as? [String: Any] else { return nil }
        func text(_ key: String) -> String {
            (request[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let title = text("titl"), subtitle = text("subt"), body = text("body")
        guard !title.isEmpty || !body.isEmpty else { return nil }
        let who = sender(fromTitle: title, subtitle: subtitle)
        return DiscordMessage(id: id, sender: who.sender, place: who.place, text: body, date: date,
                              isDirect: who.isDirect)
    }

    /// Discord titles a DM "Name", a group DM "Name (Group)" and a server message
    /// "Name (#channel, Server)".
    static func sender(fromTitle title: String, subtitle: String) -> (sender: String, place: String?, isDirect: Bool) {
        if title.hasSuffix(")") {
            let inner = title.range(of: " (#") ?? title.range(of: " (", options: .backwards)
            if let inner {
                let sender = String(title[..<inner.lowerBound])
                let place = String(title[title.index(inner.lowerBound, offsetBy: 2)..<title.index(before: title.endIndex)])
                if !sender.isEmpty, !place.isEmpty { return (sender, place, !place.hasPrefix("#")) }
            }
        }
        if !subtitle.isEmpty { return (title.isEmpty ? "Discord" : title, subtitle, !subtitle.hasPrefix("#")) }
        return (title.isEmpty ? "Discord" : title, nil, true)
    }
}
