import AppKit
import HUDKit
import SwiftUI
import SystemMetrics

/// A lightweight task manager inside Halcyon: every process with its CPU and memory use, a
/// search field, and Quit / Force Quit. Samples only while the page is open.
struct ActivityView: View {
    @State private var search = ""
    /// Click a column header to sort by it, click again to flip it. Busiest first to begin with.
    @State private var sortOrder = [KeyPathComparator(\ProcessUsage.cpu, order: .reverse),
                                    KeyPathComparator(\ProcessUsage.memory, order: .reverse)]
    @State private var selection: ProcessUsage.ID?
    @State private var forceQuitCandidate: ProcessUsage?
    @State private var failure: String?
    private var processes: ProcessMonitor { .shared }
    private var cpu: CPUMonitor { .shared }
    private var memory: MemoryMonitor { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                PageHeader(title: "Activity", subtitle: "What is using your Mac right now.")
                SearchBox(text: $search, prompt: "Search")
                    .frame(width: 200)
            }

            HStack(spacing: 10) {
                SummaryTile(title: "CPU", value: HUDFormat.percent(cpu.usage), detail: "\(cpu.cores.count) cores")
                SummaryTile(title: "Memory", value: HUDFormat.bytes(memory.used),
                            detail: "of \(HUDFormat.bytes(memory.total))")
                SummaryTile(title: "Memory pressure", value: pressureText, detail: "Swap \(HUDFormat.bytes(memory.swapUsed))",
                            tint: pressureTint)
                SummaryTile(title: "Processes", value: "\(processes.processes.count)", detail: "readable by Halcyon")
            }

            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Name", value: \.name) { process in
                    HStack(spacing: 7) {
                        Image(nsImage: ProcessIcons.icon(for: process))
                            .resizable()
                            .frame(width: 16, height: 16)
                        Text(process.name).lineLimit(1)
                    }
                }
                TableColumn("CPU", value: \.cpu) { process in
                    Text(HUDFormat.percent(process.cpu, decimals: 1)).monospacedDigit()
                }
                .width(min: 60, ideal: 70, max: 90)
                TableColumn("Memory", value: \.memory) { process in
                    Text(HUDFormat.bytes(process.memory)).monospacedDigit()
                }
                .width(min: 70, ideal: 90, max: 120)
                TableColumn("PID", value: \.pid) { process in
                    Text(String(process.pid)).monospacedDigit().foregroundStyle(.secondary)
                }
                .width(min: 50, ideal: 60, max: 80)
            }
            // The list sits on a card like everything else, and scrolls inside its rounded
            // edge instead of being cut off by the footer.
            .alternatingRowBackgrounds(.disabled)
            .onChange(of: sortOrder) { old, new in
                // A number column picked for the first time starts with the biggest on top,
                // like Activity Monitor; names and PIDs start from the top of the alphabet.
                guard let first = new.first, first.keyPath != old.first?.keyPath,
                      first.keyPath == \ProcessUsage.cpu || first.keyPath == \ProcessUsage.memory,
                      first.order == .forward else { return }
                sortOrder[0].order = .reverse
            }
            .seeThroughUnderTheme()
            .padding(.vertical, 4)
            .background(CardSurface())
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .contextMenu(forSelectionType: ProcessUsage.ID.self) { ids in
                if let process = findProcess(ids.first) {
                    Button("Quit \(process.name)") { quit(process, force: false) }
                    Button("Force Quit \(process.name)…") { forceQuitCandidate = process }
                    if let path = process.bundleURL?.path ?? process.path {
                        Divider()
                        Button("Show in Finder") { _ = NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "") }
                    }
                }
            }

            HStack {
                Text("CPU is a share of one core, like Activity Monitor. Processes owned by macOS can't be quit from here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Quit") { if let p = selected { quit(p, force: false) } }
                    .disabled(selected == nil)
                Button("Force Quit…", role: .destructive) { forceQuitCandidate = selected }
                    .disabled(selected == nil)
            }
        }
        .padding(Theme.pagePadding)
        .navigationTitle("Activity")
        .task { await ProcessMonitor.shared.demand() }
        .task { await CPUMonitor.shared.demand() }
        .task { await MemoryMonitor.shared.demand() }
        .confirmationDialog("Force quit \(forceQuitCandidate?.name ?? "")?",
                            isPresented: Binding(get: { forceQuitCandidate != nil },
                                                 set: { if !$0 { forceQuitCandidate = nil } }),
                            presenting: forceQuitCandidate) { process in
            Button("Force Quit", role: .destructive) { quit(process, force: true) }
        } message: { _ in
            Text("It stops immediately, and anything unsaved in it is lost.")
        }
        .alert("Couldn't quit the process", isPresented: Binding(get: { failure != nil },
                                                                 set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    private var rows: [ProcessUsage] {
        let all = processes.processes
        let matching = search.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(search) }
        // Ties fall through to the earlier sort keys, then to the PID, so rows with equal
        // values (all the idle 0.0 % ones) don't swap places on every refresh.
        return matching.sorted { a, b in
            for comparator in sortOrder {
                switch comparator.compare(a, b) {
                case .orderedAscending: return true
                case .orderedDescending: return false
                case .orderedSame: continue
                }
            }
            return a.pid < b.pid
        }
    }

    private var selected: ProcessUsage? { findProcess(selection) }

    private func findProcess(_ id: ProcessUsage.ID?) -> ProcessUsage? {
        guard let id else { return nil }
        return processes.processes.first { $0.pid == id }
    }

    private var pressureText: String {
        switch memory.pressure {
        case .normal: return "Normal"
        case .warning: return "Elevated"
        case .critical: return "Critical"
        }
    }

    private var pressureTint: Color? {
        switch memory.pressure {
        case .normal: return nil
        case .warning: return Palette.caution
        case .critical: return Palette.critical
        }
    }

    private func quit(_ process: ProcessUsage, force: Bool) {
        if !ProcessActions.quit(process, force: force) {
            failure = "macOS didn't let Halcyon quit \(process.name). It probably belongs to the system or another user."
        }
    }
}

private struct SummaryTile: View {
    let title: String
    let value: String
    let detail: String
    var tint: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(tint ?? .primary)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CardSurface())
    }
}
