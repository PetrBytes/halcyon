import Foundation

/// Where Claude Code and the Claude app keep their files, and where Halcyon keeps its own.
struct ClaudePaths {
    var home: URL

    static var standard: ClaudePaths { ClaudePaths(home: FileManager.default.homeDirectoryForCurrentUser) }

    var claudeDir: URL { home.appendingPathComponent(".claude", isDirectory: true) }
    var settings: URL { claudeDir.appendingPathComponent("settings.json") }
    /// Transcript folders (newer Claude Code versions can use ~/.config/claude).
    var projectRoots: [URL] {
        [claudeDir.appendingPathComponent("projects", isDirectory: true),
         home.appendingPathComponent(".config/claude/projects", isDirectory: true)]
    }
    var script: URL { claudeDir.appendingPathComponent(ClaudeStatusHook.scriptName) }
    /// Halcyon's copy of what Claude Code reports to its status line.
    var statusDir: URL { home.appendingPathComponent("Library/Application Support/Halcyon/Claude", isDirectory: true) }
    var latestStatus: URL { statusDir.appendingPathComponent("latest.json") }
    var sessionStatusDir: URL { statusDir.appendingPathComponent("sessions", isDirectory: true) }
    var previousCommand: URL { statusDir.appendingPathComponent("previous-command") }
    var previousStatusLine: URL { statusDir.appendingPathComponent("previous-statusline.json") }
    /// Session metadata the Claude app keeps for Claude Code sessions it started.
    var appSessions: URL { home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions", isDirectory: true) }
}

/// Connects Claude Code's status line to Halcyon. Plan limits (the 5-hour and weekly
/// windows) are only available to the status line command, so Halcyon installs a tiny
/// script there that saves the data Claude Code passes in and then runs the status line the
/// user had before, if any. Nothing reads or uses the Claude login token.
public enum ClaudeStatusHook {
    static let scriptName = "halcyon-statusline.sh"

    public enum HookError: LocalizedError {
        case unreadableSettings
        public var errorDescription: String? {
            "Claude Code's settings.json couldn't be read as JSON, so it was left unchanged."
        }
    }

    static func isInstalled(_ paths: ClaudePaths) -> Bool {
        guard let settings = readSettings(paths) else { return false }
        return command(in: settings)?.contains(scriptName) == true
    }

    static func install(_ paths: ClaudePaths) throws {
        let fm = FileManager.default
        var settings: [String: Any] = [:]
        if fm.fileExists(atPath: paths.settings.path) {
            guard let current = readSettings(paths) else { throw HookError.unreadableSettings }
            settings = current
        }
        try fm.createDirectory(at: paths.sessionStatusDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.claudeDir, withIntermediateDirectories: true)
        try script.write(to: paths.script, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.script.path)

        var statusLine = settings["statusLine"] as? [String: Any] ?? [:]
        if let old = command(in: settings), !old.contains(scriptName) {
            // Keep the user's own status line running (and restorable).
            try old.write(to: paths.previousCommand, atomically: true, encoding: .utf8)
            let saved = try JSONSerialization.data(withJSONObject: statusLine, options: [.prettyPrinted])
            try saved.write(to: paths.previousStatusLine, options: .atomic)
        }
        statusLine["type"] = "command"
        statusLine["command"] = "\"\(paths.script.path)\""
        settings["statusLine"] = statusLine
        try writeSettings(settings, paths)
    }

    static func uninstall(_ paths: ClaudePaths) throws {
        let fm = FileManager.default
        if var settings = readSettings(paths), command(in: settings)?.contains(scriptName) == true {
            if let data = try? Data(contentsOf: paths.previousStatusLine),
               let old = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], !old.isEmpty {
                settings["statusLine"] = old
            } else {
                settings.removeValue(forKey: "statusLine")
            }
            try writeSettings(settings, paths)
        }
        for url in [paths.script, paths.previousCommand, paths.previousStatusLine] {
            try? fm.removeItem(at: url)
        }
    }

    // MARK: Reading what the script saved

    struct SessionStatus: Equatable {
        var sessionID: String?
        var name: String?
        var contextPercent: Double?
        var limits: ClaudePlanLimits?
    }

    /// Parses one status line JSON payload (see Claude Code's status line docs).
    static func parse(_ data: Data, reportedAt: Date) -> SessionStatus? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var status = SessionStatus()
        status.sessionID = o["session_id"] as? String
        status.name = (o["session_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        status.contextPercent = ((o["context_window"] as? [String: Any])?["used_percentage"] as? NSNumber)?.doubleValue
        if let limits = o["rate_limits"] as? [String: Any] {
            func window(_ key: String) -> ClaudePlanLimits.Window? {
                guard let w = limits[key] as? [String: Any],
                      let used = (w["used_percentage"] as? NSNumber)?.doubleValue else { return nil }
                var reset: Date?
                if let n = w["resets_at"] as? NSNumber {
                    reset = Date(timeIntervalSince1970: n.doubleValue)
                } else if let s = w["resets_at"] as? String, let t = Clock.epoch(iso: s) {
                    reset = Date(timeIntervalSince1970: t)
                }
                return ClaudePlanLimits.Window(usedPercent: used, resetsAt: reset)
            }
            let parsed = ClaudePlanLimits(fiveHour: window("five_hour"), sevenDay: window("seven_day"), reportedAt: reportedAt)
            if parsed.fiveHour != nil || parsed.sevenDay != nil { status.limits = parsed }
        }
        return status
    }

    // MARK: Settings file

    static func readSettings(_ paths: ClaudePaths) -> [String: Any]? {
        guard let data = try? Data(contentsOf: paths.settings) else { return nil }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func command(in settings: [String: Any]) -> String? {
        (settings["statusLine"] as? [String: Any])?["command"] as? String
    }

    private static func writeSettings(_ settings: [String: Any], _ paths: ClaudePaths) throws {
        let fm = FileManager.default
        let backup = paths.settings.appendingPathExtension("halcyon-backup")
        if fm.fileExists(atPath: paths.settings.path), !fm.fileExists(atPath: backup.path) {
            try? fm.copyItem(at: paths.settings, to: backup)
        }
        let data = try JSONSerialization.data(withJSONObject: settings,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: paths.settings, options: .atomic)
    }

    /// Saves the status JSON for Halcyon, then hands it to the previous status line command.
    static let script = #"""
    #!/bin/sh
    # Added by Halcyon so its Claude widget can show your plan limits and session names.
    # It saves the status data Claude Code passes in, then runs the status line you had
    # before (if any). Disconnect it from the Claude widget's settings in Halcyon.
    dir="$HOME/Library/Application Support/Halcyon/Claude"
    input=$(cat)
    mkdir -p "$dir/sessions" 2>/dev/null
    printf '%s' "$input" > "$dir/.latest.$$" && mv -f "$dir/.latest.$$" "$dir/latest.json"
    sid=$(printf '%s' "$input" | tr -d '\n' | sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\([A-Za-z0-9_-]*\)".*/\1/p')
    if [ -n "$sid" ]; then
      printf '%s' "$input" > "$dir/sessions/.$sid.$$" && mv -f "$dir/sessions/.$sid.$$" "$dir/sessions/$sid.json"
    fi
    if [ -s "$dir/previous-command" ]; then
      printf '%s' "$input" | sh -c "$(cat "$dir/previous-command")"
    fi

    """#
}
