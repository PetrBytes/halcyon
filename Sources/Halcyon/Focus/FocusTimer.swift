import AppKit
import HUDKit
import Observation
import SwiftUI
import UserNotifications

/// A focus timer: work for a set time, then a notification says to take a break.
///
/// One timer for the end time and nothing else. The widget counts down once a second only
/// while it is on screen and the timer runs.
@MainActor @Observable
final class FocusTimer {
    static let shared = FocusTimer()

    /// When the current session ends; nil while no session runs.
    private(set) var endsAt: Date?
    /// How long the current session is, for the progress ring.
    private(set) var length: TimeInterval = 25 * 60
    /// Sessions finished today.
    private(set) var finishedToday = 0

    var isRunning: Bool { endsAt != nil }

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var countedDay = Calendar.current.startOfDay(for: Date())

    enum Keys {
        /// Int, minutes per session. Default 25.
        static let minutes = "focus.minutes"
    }

    static let choices = [15, 25, 30, 45, 60, 90]
    static var minutes: Int { UserDefaults.standard.object(forKey: Keys.minutes) as? Int ?? 25 }

    func toggle() {
        if isRunning { stop() } else { start() }
    }

    func start(minutes: Int? = nil) {
        let length = TimeInterval(max(1, minutes ?? Self.minutes) * 60)
        self.length = length
        let end = Date().addingTimeInterval(length)
        endsAt = end
        timer?.invalidate()
        let timer = Timer(fire: end, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { FocusTimer.shared.finish() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        Task { _ = await TemperatureAlerts.requestPermission() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        endsAt = nil
    }

    /// Seconds left, 0 when no session runs.
    func remaining(at now: Date = Date()) -> TimeInterval {
        guard let endsAt else { return 0 }
        return max(0, endsAt.timeIntervalSince(now))
    }

    private func finish() {
        stop()
        let today = Calendar.current.startOfDay(for: Date())
        if today != countedDay {
            countedDay = today
            finishedToday = 0
        }
        finishedToday += 1
        let content = UNMutableNotificationContent()
        content.title = "Focus session done"
        content.body = "\(Self.minutes) minutes of focus. Time for a short break."
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "focus-done", content: content, trigger: nil))
    }

    /// "24:59", or "1:04:59" past an hour.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.up))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%ld:%02ld:%02ld", h, m, s) : String(format: "%ld:%02ld", m, s)
    }
}

/// The focus timer as a HUD widget: the time left and a ring.
struct FocusWidget: HUDWidget {
    static let info = WidgetInfo(
        id: "halcyon.focus", title: "Focus Timer", symbol: "timer",
        summary: "Time left in your focus session. Start one from the quick menu.",
        features: [WidgetFeature("count", "Show sessions done today")],
        width: 220, defaultPosition: HUDPosition(x: 0.5, y: 0.1))

    @MainActor static func content(_ context: WidgetContext) -> some View {
        FocusWidgetView(context: context)
    }
}

private struct FocusWidgetView: View {
    let context: WidgetContext
    private var focus: FocusTimer { .shared }

    var body: some View {
        HUDCard("Focus", symbol: "timer", tint: Brand.ember) {
            if focus.isRunning {
                // Ticks once a second, and only while a session runs.
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let left = focus.remaining(at: timeline.date)
                    HStack(spacing: 12) {
                        ZStack {
                            Circle().stroke(Color.primary.opacity(0.12), lineWidth: 4)
                            Circle()
                                .trim(from: 0, to: focus.length > 0 ? left / focus.length : 0)
                                .stroke(Brand.ember, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        .frame(width: 34, height: 34)
                        Text(FocusTimer.clock(left))
                            .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                    }
                }
            } else {
                Text("No session running").foregroundStyle(.secondary)
            }
            if context.isOn("count"), focus.finishedToday > 0 {
                Text("\(focus.finishedToday) done today").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}
