import FanControlCore
import Foundation
import UserNotifications

/// Posts a macOS notification when the hottest reliable sensor reaches a temperature the
/// user picked (Settings › Alerts), like iStat Menus' and TG Pro's temperature alerts.
///
/// Fires once, then re-arms only after the temperature has dropped 5 °C below the limit,
/// so a Mac sitting right at the limit doesn't spam notifications.
@MainActor
final class TemperatureAlerts {
    static let thresholdKey = "alertTemperature"   // °C; 0 = off
    static let rearmBelow = 5.0

    private var armed = true

    var threshold: Double {
        UserDefaults.standard.double(forKey: Self.thresholdKey)
    }

    func check(sensors: [Sensor]) {
        let limit = threshold
        guard limit > 0 else { armed = true; return }
        guard let hottest = sensors.first(where: { $0.id == "virtual.all.max" }) else { return }
        if armed, hottest.celsius >= limit {
            armed = false
            Self.post(title: "Your Mac is running hot",
                      body: "\(hottest.name) reached \(Format.temp(hottest.celsius)) (alert at \(Format.temp(limit))).")
        } else if !armed, hottest.celsius < limit - Self.rearmBelow {
            armed = true
        }
    }

    /// Asks for permission the first time. Returns a message if notifications are blocked.
    static func requestPermission() async -> String? {
        let center = UNUserNotificationCenter.current()
        do {
            let ok = try await center.requestAuthorization(options: [.alert, .sound])
            return ok ? nil : "Notifications are turned off for Mac Fan Control. Turn them on in System Settings › Notifications."
        } catch {
            return "macOS didn't allow notifications: \(error.localizedDescription)"
        }
    }

    static func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: "temperature-alert", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
