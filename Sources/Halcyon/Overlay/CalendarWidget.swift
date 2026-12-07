import AppKit
import EventKit
import HUDKit
import SwiftUI

/// Your next events from the Calendar app's calendars (iCloud, Google, Exchange: whatever
/// macOS has), with a countdown to the next one and a Join button when it has a call link.
///
/// Reads only while the widget is on screen: once a minute, and when the calendars change.
struct CalendarWidget: HUDWidget {
    static let info = WidgetInfo(
        id: "halcyon.calendar", title: "Calendar", symbol: "calendar",
        summary: "Your next events today and tomorrow, with a countdown to the next one.",
        features: [
            WidgetFeature("allDay", "All-day events", on: false),
            WidgetFeature("tomorrow", "Tomorrow too"),
        ],
        width: 260, defaultPosition: HUDPosition(x: 0, y: 0.7))

    @MainActor static func content(_ context: WidgetContext) -> some View {
        CalendarWidgetView(context: context)
    }
}

@MainActor
final class CalendarReader {
    static let shared = CalendarReader()
    let store = EKEventStore()

    var status: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }

    var canRead: Bool {
        if #available(macOS 14.0, *) { return status == .fullAccess }
        return status == .authorized
    }

    func requestAccess() async -> Bool {
        (try? await store.requestFullAccessToEvents()) ?? false
    }

    func upcoming(tomorrow: Bool, allDay: Bool, limit: Int = 4) -> [EKEvent] {
        guard canRead else { return [] }
        let now = Date()
        let calendar = Calendar.current
        let days = tomorrow ? 2 : 1
        guard let end = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)) else { return [] }
        let predicate = store.predicateForEvents(withStart: now, end: end, calendars: nil)
        return store.events(matching: predicate)
            .filter { (allDay || !$0.isAllDay) && $0.endDate > now && $0.status != .canceled }
            .sorted { $0.startDate < $1.startDate }
            .prefix(limit)
            .map { $0 }
    }

    /// A video call link in the event's URL, location or notes (Zoom, Meet, Teams, Webex, FaceTime).
    static func callLink(_ event: EKEvent) -> URL? {
        if let url = event.url, isCall(url) { return url }
        let text = [event.location, event.notes].compactMap { $0 }.joined(separator: " ")
        guard !text.isEmpty,
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap(\.url).first(where: isCall)
    }

    private static func isCall(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "facetime.apple.com"]
            .contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

private struct CalendarWidgetView: View {
    let context: WidgetContext
    @State private var events: [EKEvent] = []
    @State private var canRead = CalendarReader.shared.canRead
    @State private var now = Date()

    var body: some View {
        let tomorrow = context.isOn("tomorrow")
        let allDay = context.isOn("allDay")
        HUDCard("Calendar", symbol: "calendar") {
            if !canRead {
                if CalendarReader.shared.status == .notDetermined {
                    HUDPlaceholder(symbol: "calendar", title: "Allow Halcyon to read your calendars",
                                   message: "Events stay on your Mac. Halcyon only shows them here.",
                                   actionTitle: "Allow…") {
                        Task {
                            canRead = await CalendarReader.shared.requestAccess()
                            reload(tomorrow: tomorrow, allDay: allDay)
                        }
                    }
                } else {
                    HUDPlaceholder(symbol: "calendar", title: "Halcyon can't read your calendars",
                                   message: "Turn on Calendars for Halcyon in System Settings › Privacy & Security.")
                }
            } else if events.isEmpty {
                Text(tomorrow ? "Nothing until the day after tomorrow." : "Nothing else today.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                ForEach(Array(events.enumerated()), id: \.offset) { index, event in
                    row(event, first: index == 0)
                }
            }
        } accessory: {
            if let next = events.first, canRead { Text(countdown(to: next)) }
        }
        .task(id: "\(tomorrow)\(allDay)") {
            let changes = NotificationCenter.default.notifications(named: .EKEventStoreChanged)
            reload(tomorrow: tomorrow, allDay: allDay)
            // Once a minute for the countdown, and at once when the calendars change.
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in
                    for await _ in changes { reload(tomorrow: tomorrow, allDay: allDay) }
                }
                group.addTask { @MainActor in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(60))
                        reload(tomorrow: tomorrow, allDay: allDay)
                    }
                }
            }
        }
    }

    private func reload(tomorrow: Bool, allDay: Bool) {
        canRead = CalendarReader.shared.canRead
        now = Date()
        events = CalendarReader.shared.upcoming(tomorrow: tomorrow, allDay: allDay)
    }

    @ViewBuilder
    private func row(_ event: EKEvent, first: Bool) -> some View {
        HStack(spacing: 8) {
            Capsule().fill(Color(nsColor: event.calendar.color)).frame(width: 3, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title ?? "Untitled").font(.system(size: 12, weight: first ? .semibold : .regular)).lineLimit(1)
                Text(timeText(event)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer(minLength: 4)
            if first, let link = CalendarReader.callLink(event) {
                Button("Join") { NSWorkspace.shared.open(link) }
                    .controlSize(.small)
            }
        }
    }

    private func timeText(_ event: EKEvent) -> String {
        if event.isAllDay { return "All day" }
        let day = Calendar.current.isDateInToday(event.startDate) ? "" : "Tomorrow "
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return day + f.string(from: event.startDate) + " – " + f.string(from: event.endDate)
    }

    private func countdown(to event: EKEvent) -> String {
        if event.startDate <= now { return "Now" }
        let minutes = Int(event.startDate.timeIntervalSince(now) / 60)
        if minutes < 60 { return "in \(max(minutes, 1)) min" }
        let hours = minutes / 60
        return hours < 24 ? "in \(hours) h \(minutes % 60) min" : "Tomorrow"
    }
}
