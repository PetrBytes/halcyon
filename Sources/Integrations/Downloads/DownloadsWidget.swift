import AppKit
import HUDKit
import SwiftUI

/// Downloads in progress from any browser, and the newest files in ~/Downloads.
public struct DownloadsWidget: HUDWidget {
    public static let info = WidgetInfo(
        id: "integrations.downloads", title: "Downloads", symbol: "arrow.down.circle",
        summary: "Downloads in progress from any browser, and your newest files.",
        features: [
            WidgetFeature("active", "Downloads in progress"),
            WidgetFeature("speed", "Speed and time left"),
            WidgetFeature("recent", "Recent files"),
            WidgetFeature("details", "Size and age of each file"),
            WidgetFeature("source", "Website each file came from"),
        ],
        width: 280, defaultPosition: HUDPosition(x: 1, y: 0.75))

    @MainActor public static func content(_ context: WidgetContext) -> some View {
        DownloadsWidgetView(context: context)
    }

    @MainActor public static func settings(_ context: WidgetContext) -> some View {
        Picker("Recent files to show", selection: context.binding("recentCount", default: "5")) {
            ForEach(["3", "5", "8"], id: \.self) { Text($0).tag($0) }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 260)
    }
}

private struct DownloadsWidgetView: View {
    let context: WidgetContext
    private var monitor: DownloadsMonitor { .shared }
    private var recentCount: Int { Int(context.option("recentCount") ?? "") ?? 5 }

    var body: some View {
        HUDCard("Downloads", symbol: "arrow.down.circle") {
            if monitor.accessDenied {
                HUDPlaceholder(symbol: "folder.badge.questionmark", title: "Can't see your Downloads folder",
                               message: "Allow Halcyon in System Settings › Privacy & Security › Files and Folders.",
                               actionTitle: "Open Privacy Settings") { monitor.openPrivacySettings() }
            } else {
                content
            }
        } accessory: {
            if !monitor.active.isEmpty { Text("\(monitor.active.count) active") }
        }
        .task(id: recentCount) {
            monitor.recentLimit = recentCount
            await monitor.demand()
        }
    }

    @ViewBuilder private var content: some View {
        let showActive = context.isOn("active") && !monitor.active.isEmpty
        if showActive {
            ForEach(monitor.active) { ActiveRow(item: $0, showSpeed: context.isOn("speed")) }
        }
        if context.isOn("recent") {
            if !monitor.recent.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(monitor.recent) { RecentRow(item: $0, context: context) }
                }
            } else if !showActive {
                Text("No downloads yet").foregroundStyle(.secondary)
            }
        } else if !showActive {
            Text("Nothing downloading").foregroundStyle(.secondary)
        }
    }
}

private struct ActiveRow: View {
    let item: ActiveDownload
    let showSpeed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                if let f = item.fraction {
                    Text(IntegrationFormat.percent(f * 100)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            HUDMeter(item.fraction ?? 0.04, tint: .blue)
            if showSpeed {
                Text(status).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
        }
    }

    private var status: String {
        var parts: [String] = []
        if let total = item.total {
            parts.append("\(IntegrationFormat.bytes(item.completed)) of \(IntegrationFormat.bytes(total))")
        } else {
            parts.append(IntegrationFormat.bytes(item.completed))
        }
        if let speed = item.bytesPerSecond, speed > 0 { parts.append(IntegrationFormat.speed(speed)) }
        if let left = item.secondsLeft, left.isFinite, left > 0 { parts.append("\(IntegrationFormat.duration(left)) left") }
        return parts.joined(separator: " · ")
    }
}

private struct RecentRow: View {
    let item: RecentDownload
    let context: WidgetContext
    private var monitor: DownloadsMonitor { .shared }

    var body: some View {
        let row = HStack(spacing: 8) {
            Image(nsImage: monitor.icon(for: item.url))
                .resizable()
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        if context.isInteractive {
            row
                .onTapGesture(count: 2) { monitor.open(item.url) }
                .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
                .contextMenu {
                    Button("Open") { monitor.open(item.url) }
                    Button("Show in Finder") { monitor.reveal(item.url) }
                }
                .help("Double-click to open, or drag it somewhere")
        } else {
            row
        }
    }

    private var detail: String {
        var parts: [String] = []
        if context.isOn("details") {
            if let size = item.size { parts.append(IntegrationFormat.bytes(size)) }
            parts.append(IntegrationFormat.ago(item.added))
        }
        if context.isOn("source"), let source = item.source { parts.append(source) }
        return parts.joined(separator: " · ")
    }
}
