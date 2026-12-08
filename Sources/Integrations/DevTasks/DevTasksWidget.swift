import HUDKit
import SwiftUI

/// Work in progress: Claude Code sessions, builds and compilers, long terminal commands.
public struct DevTasksWidget: HUDWidget {
    public static let info = WidgetInfo(
        id: "integrations.devtasks", title: "Dev Tasks", symbol: "hammer",
        summary: "Running builds, terminal jobs and Claude Code sessions.",
        features: [
            WidgetFeature("claude", "Claude Code sessions"),
            WidgetFeature("builds", "Builds and compilers"),
            WidgetFeature("jobs", "Long-running terminal commands"),
            WidgetFeature("branch", "Project and git branch"),
            WidgetFeature("cpu", "CPU use"),
            WidgetFeature("finished", "Recently finished"),
        ],
        width: 280, defaultPosition: HUDPosition(x: 0, y: 0.75))

    @MainActor public static func content(_ context: WidgetContext) -> some View {
        DevTasksWidgetView(context: context)
    }
}

private struct DevTasksWidgetView: View {
    let context: WidgetContext
    private var monitor: DevTasksMonitor { .shared }

    var body: some View {
        let now = Date()
        let tasks = monitor.running.filter {
            ($0.kind == .build && context.isOn("builds")) || ($0.kind == .job && context.isOn("jobs"))
        }
        let sessions = context.isOn("claude")
            ? Array(ClaudeMonitor.shared.usage.sessions.filter { $0.isOpen(now: now) && $0.activity(now: now) != .idle }.prefix(3))
            : []
        let finished = context.isOn("finished") ? Array(monitor.finished.prefix(3)) : []
        HUDCard("Dev Tasks", symbol: "hammer") {
            if tasks.isEmpty && sessions.isEmpty && finished.isEmpty {
                Text("Nothing running").foregroundStyle(.secondary)
            }
            ForEach(sessions) { ClaudeSessionRow(session: $0, now: now) }
            ForEach(tasks) { TaskRow(task: $0, showBranch: context.isOn("branch"), showCPU: context.isOn("cpu")) }
            if !finished.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(finished) { FinishedRow(task: $0, now: now) }
                }
                .padding(.top, tasks.isEmpty && sessions.isEmpty ? 0 : 2)
            }
        } accessory: {
            let count = tasks.count + sessions.count
            if count > 0 { Text("\(count) running") }
        }
        .task { await monitor.demand() }
        .task(id: context.isOn("claude")) {
            if context.isOn("claude") { await ClaudeMonitor.shared.demand() }
        }
    }
}

private struct TaskRow: View {
    let task: DevTask
    let showBranch: Bool
    let showCPU: Bool
    @Environment(\.hudAppearance) private var appearance

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: task.kind == .build ? "hammer.fill" : "terminal")
                .font(.system(size: 11))
                .foregroundStyle(task.kind == .build ? Palette.ember : appearance.meter)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(task.title).lineLimit(1)
                if showBranch, let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 1) {
                Text(task.started, style: .timer).monospacedDigit()
                if showCPU, task.cpu >= 1 {
                    Text("\(Int(task.cpu.rounded()))% CPU")
                        .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
    }

    private var detail: String? {
        let parts = [task.project, task.branch].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private struct ClaudeSessionRow: View {
    let session: SessionUsage
    let now: Date

    var body: some View {
        let working = session.activity(now: now) == .working
        HStack(spacing: 8) {
            Image(systemName: "sparkle")
                .font(.system(size: 11))
                .foregroundStyle(working ? Palette.good : Palette.warning)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.title).lineLimit(1)
                Text([session.project, working ? "Claude is working" : "Waiting for you"]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct FinishedRow: View {
    let task: FinishedDevTask
    let now: Date

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Palette.good)
                .frame(width: 14)
            Text(task.title).lineLimit(1).foregroundStyle(.secondary)
            Spacer(minLength: 6)
            Text("\(IntegrationFormat.duration(task.duration)) · \(IntegrationFormat.ago(task.ended, now: now))")
                .font(.system(size: 11)).foregroundStyle(.tertiary).monospacedDigit()
        }
    }
}
