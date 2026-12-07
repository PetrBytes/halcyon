import Foundation

/// Short number and time formats shared by the integration widgets.
public enum IntegrationFormat {
    /// 950 → "950", 12_300 → "12K", 1_234_567 → "1.23M".
    public static func tokens(_ n: Int) -> String {
        let d = Double(n)
        switch n {
        case ..<1000: return "\(n)"
        case ..<10_000: return String(format: "%.1fK", d / 1e3)
        case ..<1_000_000: return String(format: "%.0fK", d / 1e3)
        case ..<10_000_000: return String(format: "%.2fM", d / 1e6)
        case ..<1_000_000_000: return String(format: "%.1fM", d / 1e6)
        default: return String(format: "%.2fB", d / 1e9)
        }
    }

    public static func cost(_ usd: Double) -> String {
        if usd <= 0 { return "$0" }
        if usd < 0.01 { return "<$0.01" }
        if usd < 1000 { return String(format: "$%.2f", usd) }
        return String(format: "$%.0f", usd)
    }

    public static func percent(_ value: Double) -> String { String(format: "%.0f%%", value) }

    public static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    public static func speed(_ bytesPerSecond: Double) -> String { bytes(Int64(bytesPerSecond)) + "/s" }

    /// 42 → "42s", 135 → "2m 15s", 7300 → "2h 1m".
    public static func duration(_ seconds: TimeInterval) -> String {
        let t = max(0, Int(seconds.rounded()))
        if t < 60 { return "\(t)s" }
        if t < 3600 { return t % 60 == 0 || t >= 600 ? "\(t / 60)m" : "\(t / 60)m \(t % 60)s" }
        let h = t / 3600, m = (t % 3600) / 60
        return h < 24 ? "\(h)h \(m)m" : "\(h / 24)d \(h % 24)h"
    }

    /// "just now", "5m ago", "3h ago", "2d ago", then a date.
    public static func ago(_ date: Date, now: Date = Date()) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return "just now" }
        if s < 3600 { return "\(Int(s / 60))m ago" }
        if s < 86400 { return "\(Int(s / 3600))h ago" }
        if s < 7 * 86400 { return "\(Int(s / 86400))d ago" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// When a limit resets: "in 42m", "in 3h 5m", or "Thu 9:00 AM".
    public static func reset(_ date: Date, now: Date = Date()) -> String {
        let s = date.timeIntervalSince(now)
        if s <= 60 { return "in a moment" }
        if s < 3600 { return "in \(Int(s / 60))m" }
        if s < 86400 { return "in \(Int(s / 3600))h \(Int(s.truncatingRemainder(dividingBy: 3600) / 60))m" }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}
