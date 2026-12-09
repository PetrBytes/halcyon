import HalcyonLink
import SwiftUI

/// The devices of the PC down the left side, each with its reading and a small graph. A click
/// opens the device's page; the overview is at the top.
struct SessionSidebar: View {
    let palette: SessionPalette
    let settings: PCSessionSettings
    private var link: LinkSession { .shared }
    private var store: PCSessionStore { .shared }

    struct Item: Identifiable {
        let page: SessionPage
        let symbol: String
        let title: String
        var subtitle: String?
        var value: String?
        var values: [Double] = []
        var maxValue: Double?
        let tint: Color
        var id: String { "\(page)" }
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(items) { item in
                    Row(item: item, selected: selected(item.page), palette: palette) {
                        store.open(item.page)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .frame(width: 244)
        .background(Color.black.opacity(0.18))
        .overlay(alignment: .trailing) { Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1) }
    }

    private func selected(_ page: SessionPage) -> Bool { page == store.page }

    private var items: [Item] {
        let s = link.stats
        let info = link.info
        let h = link.history
        let p = palette
        var list: [Item] = [
            Item(page: .overview, symbol: "square.grid.2x2", title: "Overview", subtitle: info?.host, tint: p.primary),
            Item(page: .cpu, symbol: "cpu", title: "CPU", subtitle: info?.cpu, value: LinkFormat.percent(s?.cpu),
                 values: h.cpu.values, maxValue: 1, tint: p.primary),
        ]
        if s?.gpu != nil || info?.gpu != nil {
            list.append(Item(page: .gpu, symbol: "rectangle.3.group", title: "GPU", subtitle: info?.gpu,
                             value: LinkFormat.percent(s?.gpu), values: h.gpu.values, maxValue: 1, tint: p.secondary))
        }
        let ram = s?.ramTotal ?? info?.ram
        list.append(Item(page: .memory, symbol: "memorychip", title: "Memory",
                         subtitle: s?.ramUsed.map { "\(LinkFormat.bytes($0)) of \(LinkFormat.bytes(ram))" },
                         value: h.memory.last.map { LinkFormat.percent($0) }, values: h.memory.values, maxValue: 1,
                         tint: p.tertiary))
        for d in s?.disks ?? [] {
            let model = info?.disk(d.i)
            let letters = d.letters.map { " (\($0))" } ?? ""
            list.append(Item(page: .disk(d.i), symbol: model?.ssd == false ? "internaldrive" : "internaldrive.fill",
                             title: "Disk \(d.i)\(letters)", subtitle: model?.model ?? model?.kind,
                             value: LinkFormat.percent(d.a), values: h.disks[d.i]?.active.values ?? [], maxValue: 1,
                             tint: p.cool))
        }
        if s?.disks == nil, s?.diskRead != nil {
            list.append(Item(page: .disk(0), symbol: "internaldrive", title: "Disks",
                             value: LinkFormat.rate((s?.diskRead ?? 0) + (s?.diskWrite ?? 0)),
                             values: h.diskRead.values, tint: p.cool))
        }
        let adapter = s?.nets?.max { $0.rx + $0.tx < $1.rx + $1.tx }
        list.append(Item(page: .network, symbol: adapter?.symbol ?? "network", title: "Network",
                         subtitle: adapter?.name,
                         value: "↓ " + LinkFormat.rate(s?.netRx), values: h.netRx.values, tint: p.cool))
        if let w = s?.totalPower {
            list.append(Item(page: .power, symbol: "bolt.fill", title: "Power", subtitle: PowerFormat.short(s?.power, s),
                             value: String(format: "%.0f W", w), values: h.power.values, tint: p.warm))
        }
        let hottest = (s?.temps ?? []).max { $0.v < $1.v }
        let temp = hottest?.v ?? s?.cpuTemp ?? s?.gpuTemp
        list.append(Item(page: .sensors, symbol: "thermometer.medium", title: "Sensors",
                         subtitle: sensorLine(s), value: temp.map { Format.temp($0) },
                         values: h.cpuTemp.values, tint: p.warm))
        if settings.gameStats {
            let g = link.game
            list.append(Item(page: .game, symbol: "gamecontroller.fill", title: "Game",
                             subtitle: g?.isPlaying == true ? g?.name : (g?.last?.name).map { "Last: \($0)" },
                             value: g?.isPlaying == true ? g?.fps.map { String(format: "%.0f FPS", $0) } : nil,
                             values: g?.isPlaying == true ? h.fps.values : [], tint: p.tertiary))
        }
        list.append(Item(page: .processes, symbol: "list.bullet", title: "Processes",
                         subtitle: s?.processes.map { "\($0) running" }, tint: p.primary))
        if link.claude?.shared == true {
            list.append(Item(page: .claude, symbol: "sparkle", title: "Claude", tint: p.warm))
        }
        list.append(Item(page: .system, symbol: "pc", title: "This PC", subtitle: info?.os, tint: p.primary))
        return list
    }

    private func sensorLine(_ s: PCStats?) -> String? {
        let t = s?.temps?.count ?? 0, f = s?.fans?.count ?? 0
        guard t + f > 0 else { return nil }
        return [t > 0 ? "\(t) temperatures" : nil, f > 0 ? "\(f) fans" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    private struct Row: View {
        let item: Item
        let selected: Bool
        let palette: SessionPalette
        let action: () -> Void
        @State private var hovering = false
        static let height: CGFloat = 36

        var body: some View {
            Button(action: action) {
                // Every row is the same height, with or without a graph, so the list reads evenly.
                HStack(spacing: 9) {
                    Image(systemName: item.symbol)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(item.tint)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        if let subtitle = item.subtitle {
                            Text(subtitle).font(.system(size: 10.5)).foregroundStyle(palette.muted).lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 3) {
                        if let value = item.value {
                            Text(value).font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(selected ? palette.text : palette.muted)
                                .lineLimit(1)
                        }
                        if item.values.count > 1 {
                            SessionSparkline(values: item.values, maxValue: item.maxValue, tint: item.tint, slots: 40)
                                .frame(width: 64, height: 14)
                        }
                    }
                    .fixedSize()
                }
                .frame(height: Self.height)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selected ? item.tint.opacity(0.16) : Color.white.opacity(hovering ? 0.06 : 0))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? item.tint.opacity(0.45) : Color.clear, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
        }
    }
}
