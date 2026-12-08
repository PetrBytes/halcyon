import HalcyonLink
import SwiftUI

/// The session's customise panel: look, data and tiles. Changes apply live and are saved.
struct SessionCustomizePanel: View {
    let palette: SessionPalette
    private var store: PCSessionStore { .shared }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Customise").font(.system(size: 17, weight: .semibold, design: .rounded))
                Spacer()
                Button("Done") { store.customizing = false }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 10)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 22) {
                    look
                    data
                    tiles
                    Button("Reset to the default layout") { store.reset() }
                        .buttonStyle(.plain)
                        .foregroundStyle(palette.muted)
                        .font(.system(size: 12.5))
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
        .frame(width: 360)
        .frame(maxHeight: .infinity)
        .background(.ultraThinMaterial)
        .background(Color.black.opacity(0.35))
        .overlay(alignment: .leading) { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1) }
    }

    private func heading(_ text: String) -> some View {
        Text(text.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(1.1).foregroundStyle(palette.muted)
    }

    // MARK: Look

    private var look: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Look")
            HStack(spacing: 12) {
                ForEach(SessionPalette.all) { option in
                    let selected = option.id == store.settings.palette
                    Button {
                        store.settings.palette = option.id
                    } label: {
                        VStack(spacing: 6) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(LinearGradient(colors: option.sky, startPoint: .top, endPoint: .bottom))
                                HStack(spacing: 3) {
                                    ForEach([option.primary, option.secondary, option.warm], id: \.self) { c in
                                        Circle().fill(c).frame(width: 9, height: 9)
                                    }
                                }
                            }
                            .frame(width: 66, height: 44)
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(selected ? option.primary : Color.white.opacity(0.12), lineWidth: selected ? 2 : 1))
                            Text(option.name).font(.system(size: 11.5)).foregroundStyle(selected ? palette.text : palette.muted)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            labeled("Background") {
                Picker("", selection: binding(\.backdrop)) {
                    ForEach(PCSessionSettings.Backdrop.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            labeled("Spacing") {
                Picker("", selection: binding(\.density)) {
                    ForEach(PCSessionSettings.Density.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Toggle("Open in full screen", isOn: binding(\.fullScreen))
                .font(.system(size: 13))
        }
    }

    // MARK: Data

    private var data: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Data")
            labeled("Updates") {
                Picker("", selection: binding(\.every)) {
                    Text("1 s").tag(1)
                    Text("2 s").tag(2)
                    Text("5 s").tag(5)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            labeled("Graphs show") {
                Picker("", selection: binding(\.graphSeconds)) {
                    Text("1 min").tag(60)
                    Text("2 min").tag(120)
                    Text("5 min").tag(300)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Toggle("Device list on the left", isOn: binding(\.sidebar))
                .font(.system(size: 13))
            Toggle("Game frame rate", isOn: binding(\.gameStats))
                .font(.system(size: 13))
                .help("The PC watches the frames of the game in front only while this is on and a game view is shown")
            Text(estimate)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A rough figure, so the person can see what the options cost.
    private var estimate: String {
        let s = store.settings
        let shown = Set(s.tiles.filter(\.visible).map(\.kind))
        var bytes = 700.0 / Double(s.every)                                    // stats
        if shown.contains(.processes) { bytes += 4_800 / Double(max(2, s.every * 2)) }
        if s.gameStats, shown.contains(.game) { bytes += 260 }
        let rate = LinkFormat.rate(bytes)
        return "About \(rate) from the PC with these settings. Everything stays on your local network."
    }

    // MARK: Tiles

    private var tiles: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Tiles")
            VStack(spacing: 0) {
                ForEach(Array(store.settings.tiles.enumerated()), id: \.element.kind) { index, tile in
                    if index > 0 { Divider().opacity(0.3) }
                    TileRow(tile: store.binding(tile.kind), palette: palette,
                            canMoveUp: index > 0, canMoveDown: index < store.settings.tiles.count - 1,
                            move: { store.move(tile.kind, by: $0) })
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.05)))
        }
    }

    private func labeled<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12.5)).foregroundStyle(palette.muted)
            content()
        }
    }

    private func binding<Value>(_ path: WritableKeyPath<PCSessionSettings, Value>) -> Binding<Value> {
        Binding(get: { store.settings[keyPath: path] }, set: { store.settings[keyPath: path] = $0 })
    }
}

private struct TileRow: View {
    @Binding var tile: PCSessionSettings.Tile
    let palette: SessionPalette
    let canMoveUp: Bool
    let canMoveDown: Bool
    let move: (Int) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: $tile.visible).labelsHidden().toggleStyle(.checkbox)
            Image(systemName: tile.kind.symbol).frame(width: 18).foregroundStyle(tile.visible ? palette.primary : palette.muted)
            Text(tile.kind.title).font(.system(size: 13)).foregroundStyle(tile.visible ? palette.text : palette.muted)
            Spacer(minLength: 4)
            Menu {
                Picker("Size", selection: $tile.size) {
                    ForEach(PCSessionSettings.TileSize.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(tile.size.title).font(.system(size: 11.5))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(!tile.visible)
            Button { move(-1) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.plain).disabled(!canMoveUp).opacity(canMoveUp ? 1 : 0.3)
                .help("Move earlier")
            Button { move(1) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(.plain).disabled(!canMoveDown).opacity(canMoveDown ? 1 : 0.3)
                .help("Move later")
        }
        .padding(.vertical, 6)
    }
}
