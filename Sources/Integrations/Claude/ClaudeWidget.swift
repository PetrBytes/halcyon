import HUDKit
import SwiftUI

/// Claude Code usage: plan limits, tokens and estimated cost, open sessions, models.
public struct ClaudeWidget: HUDWidget {
    public static let info = WidgetInfo(
        id: "integrations.claude", title: "Claude", symbol: "sparkle",
        summary: "Claude Code tokens, estimated cost, open sessions and plan limits.",
        features: [
            WidgetFeature("limits", "Plan limits (5-hour and weekly)"),
            WidgetFeature("today", "Tokens today"),
            WidgetFeature("totals", "7-day and 30-day totals"),
            WidgetFeature("chart", "Chart of the last 7 days"),
            WidgetFeature("cost", "Estimated cost at API prices"),
            WidgetFeature("breakdown", "Input, output and cache split", on: false),
            WidgetFeature("sessions", "Open sessions"),
            WidgetFeature("models", "Models used this week", on: false),
        ],
        width: 290, defaultPosition: HUDPosition(x: 0, y: 0.3))

    @MainActor public static func content(_ context: WidgetContext) -> some View {
        ClaudeWidgetView(context: context)
    }

    @MainActor public static func settings(_ context: WidgetContext) -> some View {
        ClaudeWidgetSettings()
    }
}

private struct ClaudeWidgetView: View {
    let context: WidgetContext
    private var monitor: ClaudeMonitor { .shared }

    var body: some View {
        let usage = monitor.usage
        let showCost = context.isOn("cost")
        let now = Date()
        HUDCard("Claude", symbol: "sparkle") {
            if !monitor.loaded {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading Claude Code history…").foregroundStyle(.secondary)
                }
            } else if !usage.hasClaudeCode {
                HUDPlaceholder(symbol: "terminal", title: "No Claude Code history yet",
                               message: "Token stats come from Claude Code's transcripts on this Mac, so they appear once you use it here.")
            } else {
                if context.isOn("limits") { limits(usage) }
                if context.isOn("today") { today(usage, showCost) }
                if context.isOn("totals") { totals(usage, showCost) }
                if context.isOn("chart") { DailyBars(days: usage.daily) }
                if context.isOn("breakdown") { breakdown(usage.today.tokens) }
                if context.isOn("sessions") { sessions(usage, showCost, now) }
                if context.isOn("models") { models(usage, showCost) }
            }
        } accessory: {
            let working = usage.sessions.filter { $0.activity(now: now) == .working }.count
            if working > 0 {
                Text("\(working) working")
            } else if !usage.devices.isEmpty {
                Text("+ " + usage.devices.joined(separator: ", ")).lineLimit(1)
            }
        }
        .task { await monitor.demand() }
    }

    @ViewBuilder private func limits(_ usage: ClaudeUsageSnapshot) -> some View {
        if let limits = usage.limits {
            VStack(spacing: 8) {
                if let w = limits.fiveHour { LimitRow(label: "5-hour limit", window: w) }
                if let w = limits.sevenDay { LimitRow(label: "Weekly limit", window: w) }
                if let device = usage.limitsDevice {
                    Text("Limits as \(device) last reported them")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else if !usage.hookInstalled {
            HUDPlaceholder(symbol: "gauge.with.dots.needle.33percent", title: "Plan limits",
                           message: "Connect Claude Code to see your 5-hour and weekly limits here.",
                           actionTitle: "Connect Claude Code") { monitor.connectClaudeCode() }
        } else {
            Text("Plan limits update when Claude Code next replies on this Mac. Use in the cloud or on other computers doesn't reach it.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .lineLimit(3)
        }
    }

    private func today(_ usage: ClaudeUsageSnapshot, _ showCost: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(IntegrationFormat.tokens(usage.today.tokens.total))
                    .font(.system(size: 22, weight: .semibold)).monospacedDigit()
                Text("tokens today on this Mac").foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if showCost {
                    Text(IntegrationFormat.cost(usage.today.cost)).fontWeight(.semibold).monospacedDigit()
                }
            }
            // With nothing today, say when Claude Code last ran here, so a quiet day doesn't
            // look like a widget that stopped updating.
            if usage.today.tokens.total == 0, let last = usage.sessions.map(\.lastActivity).max() {
                Text("Last used here \(Self.relative.localizedString(for: last, relativeTo: Date())). Cloud sessions and other computers aren't counted.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    private func totals(_ usage: ClaudeUsageSnapshot, _ showCost: Bool) -> some View {
        HStack(spacing: 6) {
            HUDStat(showCost ? "7 days · \(IntegrationFormat.cost(usage.week.cost))" : "7 days",
                    IntegrationFormat.tokens(usage.week.tokens.total))
            HUDStat(showCost ? "30 days · \(IntegrationFormat.cost(usage.month.cost))" : "30 days",
                    IntegrationFormat.tokens(usage.month.tokens.total))
        }
    }

    private func breakdown(_ t: TokenCounts) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
            GridRow {
                Text("Input").foregroundStyle(.secondary)
                Text(IntegrationFormat.tokens(t.input)).monospacedDigit()
                Text("Output").foregroundStyle(.secondary)
                Text(IntegrationFormat.tokens(t.output)).monospacedDigit()
            }
            GridRow {
                Text("Cache write").foregroundStyle(.secondary)
                Text(IntegrationFormat.tokens(t.cacheWrite)).monospacedDigit()
                Text("Cache read").foregroundStyle(.secondary)
                Text(IntegrationFormat.tokens(t.cacheRead)).monospacedDigit()
            }
        }
        .font(.system(size: 11.5))
    }

    @ViewBuilder private func sessions(_ usage: ClaudeUsageSnapshot, _ showCost: Bool, _ now: Date) -> some View {
        let open = Array(usage.sessions.filter { $0.isOpen(now: now) }.prefix(4))
        if !open.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(open) { SessionRow(session: $0, now: now, showCost: showCost) }
            }
        }
    }

    @ViewBuilder private func models(_ usage: ClaudeUsageSnapshot, _ showCost: Bool) -> some View {
        if !usage.models.isEmpty {
            VStack(spacing: 3) {
                ForEach(Array(usage.models.prefix(3))) { m in
                    HStack {
                        Text(m.model).foregroundStyle(.secondary)
                        Spacer(minLength: 6)
                        Text(IntegrationFormat.tokens(m.totals.tokens.total)).monospacedDigit()
                        if showCost {
                            Text(IntegrationFormat.cost(m.totals.cost)).monospacedDigit()
                                .frame(minWidth: 52, alignment: .trailing)
                        }
                    }
                }
            }
            .font(.system(size: 11.5))
        }
    }
}

private struct LimitRow: View {
    @Environment(\.hudAppearance) private var appearance
    let label: String
    let window: ClaudePlanLimits.Window

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Text(IntegrationFormat.percent(window.usedPercent)).fontWeight(.semibold).monospacedDigit()
            }
            HUDMeter(window.usedPercent / 100, tint: tint)
            if let reset = window.resetsAt {
                Text("Resets \(IntegrationFormat.reset(reset))")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
    }

    private var tint: Color {
        window.usedPercent >= 90 ? Palette.critical : window.usedPercent >= 70 ? Palette.warning : appearance.meter
    }
}

private struct SessionRow: View {
    let session: SessionUsage
    let now: Date
    let showCost: Bool

    var body: some View {
        let activity = session.activity(now: now)
        HStack(spacing: 8) {
            Circle().fill(color(activity)).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.title).lineLimit(1)
                Text(detail(activity)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 1) {
                Text(IntegrationFormat.tokens(session.totals.tokens.total)).monospacedDigit()
                if showCost {
                    Text(IntegrationFormat.cost(session.totals.cost))
                        .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
    }

    private func color(_ activity: SessionUsage.Activity) -> Color {
        switch activity {
        case .working: return Palette.good
        case .waitingForYou: return Palette.warning
        case .idle: return .secondary
        }
    }

    private func detail(_ activity: SessionUsage.Activity) -> String {
        var parts: [String] = []
        if let device = session.device { parts.append(device) }
        if session.fromClaudeApp { parts.append("Claude app") }
        if !session.project.isEmpty { parts.append(session.project) }
        switch activity {
        case .working: parts.append("Working")
        case .waitingForYou: parts.append("Waiting for you")
        case .idle: parts.append(IntegrationFormat.ago(session.lastActivity, now: now))
        }
        if let context = session.contextPercent { parts.append("context \(IntegrationFormat.percent(context))") }
        return parts.joined(separator: " · ")
    }
}

/// Seven small bars, oldest day first; today is highlighted.
private struct DailyBars: View {
    let days: [DailyUsage]
    @Environment(\.hudAppearance) private var appearance

    var body: some View {
        let peak = max(Double(days.map(\.totals.tokens.total).max() ?? 0), 1)
        HStack(alignment: .bottom, spacing: 7) {
            ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                VStack(spacing: 3) {
                    GeometryReader { geo in
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(index == days.count - 1 ? appearance.meter.gradient : appearance.meter.opacity(0.45).gradient)
                                .frame(height: max(3, geo.size.height * Double(day.totals.tokens.total) / peak))
                        }
                    }
                    Text(day.day.formatted(.dateTime.weekday(.narrow)))
                        .font(.system(size: 9.5)).foregroundStyle(.tertiary)
                }
                .help("\(day.day.formatted(.dateTime.weekday(.wide))): \(IntegrationFormat.tokens(day.totals.tokens.total)) tokens, \(IntegrationFormat.cost(day.totals.cost))")
            }
        }
        .frame(height: 50)
    }
}

/// Extra settings in Halcyon › Widgets: the status line hook for plan limits.
private struct ClaudeWidgetSettings: View {
    private var monitor: ClaudeMonitor { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Plan limits come from Claude Code's status line. Connecting adds a small script to ~/.claude/settings.json that saves that data for Halcyon and then runs your own status line, if you have one. Halcyon never reads your Claude login.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if monitor.usage.hookInstalled {
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.good)
                    Button("Disconnect") { monitor.disconnectClaudeCode() }
                } else {
                    Button("Connect Claude Code") { monitor.connectClaudeCode() }
                }
            }
            if let error = monitor.hookError {
                Text(error).font(.callout).foregroundStyle(Palette.critical)
            }
            Toggle("Add the paired PC's Claude usage", isOn: Binding(get: { monitor.includesRemote },
                                                                       set: { monitor.setIncludesRemote($0) }))
            Text(remoteNote)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Costs are estimates at Anthropic's API list prices. On a Pro or Max plan you pay your plan's price, not this.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task { await monitor.demand() }
    }

    private var remoteNote: String {
        if let remote = monitor.remote {
            return "Counting \(remote.device) too. Halcyon Link sends only token counts and plan limits, never prompts, code or the Claude login."
        }
        return "Turn on “Count this PC's Claude usage on your Mac” in Halcyon Link on the PC. It sends only token counts and plan limits, never prompts, code or the Claude login."
    }
}
