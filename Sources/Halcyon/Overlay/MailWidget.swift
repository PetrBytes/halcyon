import AppKit
import CoreServices
import HUDKit
import SwiftUI

/// Unread mail in Apple Mail's inbox: the count and the newest few senders and subjects.
///
/// Asks Mail over Apple Events once a minute, only while the widget is on screen and only while
/// Mail is open (any Apple Event would launch it). macOS asks once for permission.
struct MailWidget: HUDWidget {
    static let info = WidgetInfo(
        id: "halcyon.mail", title: "Mail", symbol: "envelope",
        summary: "How many unread emails are in Mail's inbox, and who they're from.",
        features: [
            WidgetFeature("subjects", "Newest senders and subjects"),
        ],
        width: 260, defaultPosition: HUDPosition(x: 1, y: 0.75))

    @MainActor static func content(_ context: WidgetContext) -> some View {
        MailWidgetView(context: context)
    }
}

/// What Mail reported.
struct MailSnapshot: Equatable, Sendable {
    struct Message: Equatable, Sendable, Identifiable {
        let id: Int
        let sender: String
        let subject: String
    }
    var unread: Int
    var newest: [Message]
}

enum MailAccess: Equatable { case allowed, notAsked, denied }

/// Talks to Mail on a serial queue, so a slow reply never blocks the UI.
final class MailReader: @unchecked Sendable {
    static let shared = MailReader()
    static let bundleID = "com.apple.mail"

    private let queue = DispatchQueue(label: "Halcyon.mail", qos: .utility)
    private var script: NSAppleScript?

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Nil while Mail is closed.
    func access(ask: Bool) async -> MailAccess? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: Self.determine(ask: ask)) }
        }
    }

    private static func determine(ask: Bool) -> MailAccess? {
        guard isRunning else { return nil }
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        let any = AEEventClass(typeWildCard)
        switch AEDeterminePermissionToAutomateTarget(target.aeDesc, any, any, ask) {
        case 0: return .allowed
        case -1744: return .notAsked
        case -1743: return .denied
        default: return nil
        }
    }

    /// The inbox, or nil when Mail is closed or didn't answer. Never shows the prompt.
    func read(newest: Int) async -> MailSnapshot? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.readNow(newest: newest)) }
        }
    }

    private func readNow(newest: Int) -> MailSnapshot? {
        guard Self.determine(ask: false) == .allowed else { return nil }
        // Fields split by ASCII 31, messages by ASCII 30. Only the newest 40 messages are
        // looked at for senders, so a big inbox stays quick.
        let source = """
        tell application id "com.apple.mail"
            set fs to (ASCII character 31)
            set rs to (ASCII character 30)
            set out to ((unread count of inbox) as text)
            set wanted to \(newest)
            if wanted > 0 then
                set found to 0
                set total to count of messages of inbox
                if total > 40 then set total to 40
                repeat with i from 1 to total
                    if found is wanted then exit repeat
                    try
                        set m to message i of inbox
                        if read status of m is false then
                            set out to out & rs & (sender of m) & fs & (subject of m)
                            set found to found + 1
                        end if
                    end try
                end repeat
            end if
            return out
        end tell
        """
        if script == nil || newest != lastNewest {
            script = NSAppleScript(source: source)
            lastNewest = newest
        }
        var error: NSDictionary?
        guard let text = script?.executeAndReturnError(&error).stringValue else { return nil }
        let records = text.components(separatedBy: "\u{1E}")
        guard let count = Int(records.first ?? "") else { return nil }
        let messages = records.dropFirst().enumerated().compactMap { index, record -> MailSnapshot.Message? in
            let fields = record.components(separatedBy: "\u{1F}")
            guard fields.count == 2 else { return nil }
            return MailSnapshot.Message(id: index, sender: Self.displayName(fields[0]), subject: fields[1])
        }
        return MailSnapshot(unread: count, newest: messages)
    }

    private var lastNewest = -1

    /// "Ada Lovelace <ada@example.com>" → "Ada Lovelace".
    static func displayName(_ sender: String) -> String {
        guard let open = sender.firstIndex(of: "<") else { return sender }
        let name = sender[..<open].trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return name.isEmpty ? sender.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")) : name
    }
}

private struct MailWidgetView: View {
    let context: WidgetContext
    @State private var snapshot: MailSnapshot?
    @State private var access: MailAccess?
    @State private var running = MailReader.isRunning

    var body: some View {
        let subjects = context.isOn("subjects")
        HUDCard("Mail", symbol: "envelope") {
            if !running {
                Text("Mail isn't open.").font(.system(size: 12)).foregroundStyle(.secondary)
            } else if access == .notAsked {
                HUDPlaceholder(symbol: "envelope.badge", title: "Allow Halcyon to read Mail",
                               message: "macOS asks once. Halcyon only reads the unread count and the newest senders.",
                               actionTitle: "Allow…") {
                    Task {
                        access = await MailReader.shared.access(ask: true)
                        await refresh(subjects: subjects)
                    }
                }
            } else if access == .denied {
                HUDPlaceholder(symbol: "envelope.badge", title: "Halcyon can't read Mail",
                               message: "Turn on Mail for Halcyon in System Settings › Privacy & Security › Automation.")
            } else if let snapshot {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(snapshot.unread)").font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit()
                    Text("unread").foregroundStyle(.secondary)
                }
                if subjects {
                    ForEach(snapshot.newest) { message in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(message.sender).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            Text(message.subject).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            } else {
                Text("Reading Mail…").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .task(id: subjects) {
            // Once a minute while on screen; stops with the view.
            while !Task.isCancelled {
                await refresh(subjects: subjects)
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func refresh(subjects: Bool) async {
        running = MailReader.isRunning
        guard running else { snapshot = nil; return }
        access = await MailReader.shared.access(ask: false)
        guard access == .allowed else { return }
        if let read = await MailReader.shared.read(newest: subjects ? 3 : 0), read != snapshot {
            snapshot = read
        }
    }
}
