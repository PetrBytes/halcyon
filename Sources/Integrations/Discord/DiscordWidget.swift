import AppKit
import HUDKit
import SwiftUI

/// Discord's unread count, and previews of new messages from Discord's own notifications.
public struct DiscordWidget: HUDWidget {
    public static let info = WidgetInfo(
        id: "integrations.discord", title: "Discord", symbol: "bubble.left.and.bubble.right",
        summary: "Your unread count, and previews of new direct messages.",
        features: [
            WidgetFeature("unread", "Unread count"),
            WidgetFeature("dms", "Direct message previews"),
            WidgetFeature("servers", "Server message previews", on: false),
            WidgetFeature("text", "Message text (off shows only who wrote)"),
        ],
        width: 280, defaultPosition: .bottomRight)

    @MainActor public static func content(_ context: WidgetContext) -> some View {
        DiscordWidgetView(context: context)
    }

    @MainActor public static func settings(_ context: WidgetContext) -> some View {
        DiscordWidgetSettings()
    }
}

private struct DiscordWidgetView: View {
    let context: WidgetContext
    private var monitor: DiscordMonitor { .shared }
    private var notifications: DiscordNotificationsMonitor { .shared }

    var body: some View {
        let previews = context.isOn("dms") || context.isOn("servers")
        HUDCard("Discord", symbol: "bubble.left.and.bubble.right") {
            if context.isOn("unread") { unread }
            if previews { messageList }
            if !context.isOn("unread") && !previews {
                Text("Turn on a part of this widget in Halcyon › Widgets.").foregroundStyle(.secondary)
            }
            if context.isInteractive, monitor.isInstalled {
                Button("Open Discord") { monitor.openDiscord() }.controlSize(.small)
            }
        } accessory: {
            if let count = monitor.unreadCount, count > 0 { Text("\(count) unread") }
        }
        .task { await monitor.demand() }
        .task(id: previews) {
            if previews { await notifications.demand() }
        }
    }

    @ViewBuilder private var unread: some View {
        if !monitor.isRunning {
            Text(monitor.isInstalled ? "Discord isn't open" : "Discord isn't installed").foregroundStyle(.secondary)
        } else if let badge = monitor.badge {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(monitor.unreadCount.map { "\($0)" } ?? badge)
                    .font(.system(size: 22, weight: .semibold)).monospacedDigit()
                Text(monitor.unreadCount == 1 ? "unread message" : "unread messages").foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 3) {
                Label("No unread badge", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                Text("The count comes from the badge on Discord's Dock icon. If Discord shows unread messages but its icon has none, turn on Enable Unread Message Badge in Discord's Notifications settings.")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                    .lineLimit(3)
            }
        }
    }

    @ViewBuilder private var messageList: some View {
        let shown = recentMessages
        switch notifications.previewAccess {
        case .needsFullDiskAccess:
            HUDPlaceholder(symbol: "lock.shield", title: "Message previews",
                           message: "Previews come from Discord's notifications, which macOS keeps private. Give Halcyon Full Disk Access to show them.",
                           actionTitle: "Open Privacy Settings") { notifications.openPrivacySettings() }
        case .unavailable:
            Text("Message previews aren't available on this Mac.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
        case .unknown:
            EmptyView()
        case .granted:
            if monitor.previewsSilenced {
                HUDPlaceholder(symbol: "moon.fill", title: "No previews from Discord",
                               message: "New messages came in without a notification, which is what Do Not Disturb does. Use Invisible instead and turn off Discord's banners in macOS, and previews keep coming here quietly.",
                               actionTitle: "Silence Discord's Banners") { notifications.openDiscordNotificationSettings() }
            }
            if shown.isEmpty {
                Text("No new messages").font(.system(size: 11.5)).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(shown) { MessageRow(message: $0, showText: context.isOn("text")) }
                }
            }
        }
    }

    /// The four newest from the last two days, of the kinds switched on.
    private var recentMessages: [DiscordMessage] {
        let direct = context.isOn("dms"), servers = context.isOn("servers")
        let cutoff = Date().addingTimeInterval(-2 * 86400)
        return Array(notifications.messages.filter { ($0.isDirect ? direct : servers) && $0.date > cutoff }.prefix(4))
    }
}

private struct MessageRow: View {
    let message: DiscordMessage
    let showText: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Initial(name: message.sender)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(message.sender).fontWeight(.semibold).lineLimit(1)
                    if let place = message.place {
                        Text(place).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(IntegrationFormat.ago(message.date)).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                }
                if showText, !message.text.isEmpty {
                    Text(message.text).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }
}

/// A round badge with the sender's first letter (no avatars: they'd need Discord's servers).
private struct Initial: View {
    let name: String

    var body: some View {
        Text(name.first.map { String($0).uppercased() } ?? "?")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(Circle().fill(Color(red: 0.35, green: 0.40, blue: 0.95).gradient))
    }
}

/// Extra settings in Halcyon › Widgets: what the previews need.
private struct DiscordWidgetSettings: View {
    private var notifications: DiscordNotificationsMonitor { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The unread count is the badge on Discord's Dock icon and needs no permission. Message previews come from the notifications Discord shows, so turn those on in Discord, and on macOS 15 or later give Halcyon Full Disk Access. Halcyon never signs in to Discord or reads your account.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                switch notifications.previewAccess {
                case .granted:
                    Label("Previews are on", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.good)
                case .needsFullDiskAccess:
                    Label("Needs Full Disk Access", systemImage: "lock.fill").foregroundStyle(Palette.warning)
                    Button("Open Privacy Settings") { notifications.openPrivacySettings() }
                case .unavailable:
                    Label("Previews aren't available on this Mac", systemImage: "xmark.circle").foregroundStyle(.secondary)
                case .unknown:
                    ProgressView().controlSize(.small)
                }
            }
            Text("Previews only include what Discord chose to notify you about, and disappear when you clear the notification.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider().padding(.vertical, 2)
            Text("Quiet without losing previews").font(.callout.weight(.semibold))
            Text("Discord's Do Not Disturb stops all of its notifications, so nothing reaches the Mac to preview. To stay quiet and still see messages here: set your Discord status to Invisible (or Online), then in System Settings › Notifications › Discord set the alert style to None, turn off sounds, and leave Show in Notification Center on. Discord keeps notifying, macOS shows nothing, and this widget still gets every preview.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Discord's Notification Settings") { notifications.openDiscordNotificationSettings() }
        }
        .task { await notifications.demand() }
    }
}
