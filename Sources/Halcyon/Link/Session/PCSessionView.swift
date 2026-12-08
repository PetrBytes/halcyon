import AppKit
import HalcyonLink
import SwiftUI

/// The PC session: a full-screen dashboard of the paired PC. Tiles, sizes, order, colours,
/// backdrop and update rate are all the person's to change (the customise panel).
///
/// The overview is a grid of tiles; a click on a tile, or on a device in the list on the left,
/// opens that device in depth. Back (or Esc) returns.
///
/// Light on the network: only what is on screen is subscribed (processes and the game's frame
/// rate only while something shows them), and stats come every 1, 2 or 5 seconds.
struct PCSessionView: View {
    let onLeave: () -> Void
    let onToggleFullScreen: () -> Void

    private var link: LinkSession { .shared }
    private var store: PCSessionStore { .shared }

    var body: some View {
        let settings = store.settings
        let palette = store.palette
        ZStack(alignment: .trailing) {
            SessionBackdrop(palette: palette, backdrop: settings.backdrop)
            VStack(spacing: 0) {
                SessionHeader(palette: palette, onLeave: onLeave, onToggleFullScreen: onToggleFullScreen)
                content(settings, palette)
            }
            if store.customizing {
                SessionCustomizePanel(palette: palette)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.22), value: store.customizing)
        .foregroundStyle(palette.text)
        .environment(\.colorScheme, .dark)
        .tint(palette.primary)
        // No keyboard focus rings: the window makes its first button the key view, and its blue
        // square looked like a selection. Esc and the other keys go through the controller's monitor.
        .focusEffectDisabled()
        .task(id: demand(settings)) {
            await link.demand(demand(settings))
        }
    }

    /// Only what is on screen.
    private func demand(_ s: PCSessionSettings) -> Subscription {
        let page = store.page
        let overview = page == .overview
        let shown = overview ? Set(s.tiles.filter(\.visible).map(\.kind)) : []
        let procs = shown.contains(.processes) || [.cpu, .gpu, .memory, .processes].contains(page)
        let claude = shown.contains(.claude) || page == .claude || (s.sidebar && link.claude?.shared == true)
        let game = s.gameStats && (shown.contains(.game) || page == .game || s.sidebar)
        return Subscription(stats: true, procs: procs, claude: claude, game: game, every: s.every)
    }

    @ViewBuilder private func content(_ settings: PCSessionSettings, _ palette: SessionPalette) -> some View {
        let gap: CGFloat = settings.density == .compact ? 10 : 16
        if link.activePC == nil {
            SessionEmptyState(palette: palette)
        } else if link.stats == nil {
            SessionConnecting(palette: palette)
        } else {
            HStack(spacing: 0) {
                if settings.sidebar {
                    SessionSidebar(palette: palette, settings: settings)
                        .padding(.bottom, gap + 8)
                }
                if store.page == .overview {
                    SessionGrid(tiles: settings.tiles.filter(\.visible), gap: gap, palette: palette, settings: settings)
                        .padding(.horizontal, gap + 8)
                        .padding(.bottom, gap + 8)
                } else {
                    SessionPageView(page: store.page, palette: palette, settings: settings)
                        .padding(.top, 4)
                }
            }
        }
    }
}

// MARK: - Backdrop

/// The night sky: a deep gradient, a faint glow of the accent and a still field of stars.
/// Drawn once per size; nothing animates, so a session costs no GPU time while idle.
struct SessionBackdrop: View {
    let palette: SessionPalette
    let backdrop: PCSessionSettings.Backdrop

    var body: some View {
        ZStack {
            switch backdrop {
            case .black:
                Color.black
            case .gradient, .sky:
                LinearGradient(colors: palette.sky, startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [palette.primary.opacity(0.16), .clear], center: UnitPoint(x: 0.85, y: 0.0),
                               startRadius: 0, endRadius: 700)
                RadialGradient(colors: [palette.secondary.opacity(0.10), .clear], center: UnitPoint(x: 0.05, y: 1.0),
                               startRadius: 0, endRadius: 600)
                if backdrop == .sky { Stars() }
            }
        }
        .ignoresSafeArea()
    }

    private struct Stars: View {
        var body: some View {
            Canvas { context, size in
                // A fixed pseudo-random field: the same sky every time, no state needed.
                var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
                func next() -> Double {
                    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    return Double(seed >> 11) / Double(1 << 53)
                }
                let count = Int(size.width * size.height / 6_500)
                for _ in 0..<count {
                    let x = next() * size.width, y = next() * size.height
                    let r = 0.35 + pow(next(), 3) * 1.25
                    let alpha = 0.15 + next() * 0.6 * (1 - y / size.height * 0.6)
                    context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                                 with: .color(.white.opacity(alpha)))
                }
            }
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Header

private struct SessionHeader: View {
    let palette: SessionPalette
    let onLeave: () -> Void
    let onToggleFullScreen: () -> Void
    private var link: LinkSession { .shared }
    private var store: PCSessionStore { .shared }

    static let glyph: NSImage = {
        let image = BrandGlyph.image(height: 22)
        image.isTemplate = true
        return image
    }()

    var body: some View {
        HStack(spacing: 14) {
            if store.page != .overview {
                SessionIconButton(symbol: "chevron.left", help: "Back (Esc)", palette: palette) { _ = store.back() }
            }
            Image(nsImage: Self.glyph)
                .renderingMode(.template)
                .foregroundStyle(palette.primary)
            VStack(alignment: .leading, spacing: 2) {
                Text(link.info?.host ?? link.activePC?.name ?? "PC")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 16)
            // Everything on a wide screen; on a narrow window the extras give way first.
            ViewThatFits(in: .horizontal) {
                chips(extras: true)
                chips(extras: false)
                status
            }
            HStack(spacing: 6) {
                SessionIconButton(symbol: "slider.horizontal.3", help: "Customise", palette: palette,
                                  active: store.customizing) { store.customizing.toggle() }
                SessionIconButton(symbol: store.isFullScreen ? "arrow.down.right.and.arrow.up.left"
                                                             : "arrow.up.left.and.arrow.down.right",
                                  help: store.isFullScreen ? "Leave full screen" : "Full screen", palette: palette,
                                  action: onToggleFullScreen)
                Button(action: onLeave) {
                    Label("Leave", systemImage: "xmark")
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Leave the session (Esc)")
            }
        }
        .padding(.leading, 26)
        .padding(.trailing, 20)
        // Windowed, the title bar's height is already in the safe area.
        .padding(.top, store.isFullScreen ? 16 : 4)
        .padding(.bottom, 14)
    }

    private func chips(extras: Bool) -> some View {
        HStack(spacing: 8) {
            status
            if extras, let ms = link.latency, link.phase == .connected {
                SessionChip(symbol: "timer", text: String(format: "%.0f ms", ms), palette: palette)
                    .help("Round trip to the PC")
            }
            if extras, let rate = link.bandwidth {
                SessionChip(symbol: "arrow.down.circle", text: LinkFormat.rate(rate), palette: palette)
                    .help("What this session receives from the PC")
            }
            rateMenu
            if extras {
                TimelineView(.everyMinute) { context in
                    Text(context.date.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 13, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(palette.muted)
                }
            }
        }
        .fixedSize()
    }

    private var subtitle: String {
        let parts = [link.info?.os, link.info?.cpu, link.info?.gpu, LinkFormat.uptime(link.stats?.uptime)]
        let text = parts.compactMap { $0 }.joined(separator: "  ·  ")
        return text.isEmpty ? "Halcyon Link" : text
    }

    @ViewBuilder private var status: some View {
        switch link.phase {
        case .connected:
            SessionChip(symbol: "lock.fill", text: link.isDemo ? "Demo" : "Live", palette: palette, dot: .green)
                .help(link.isDemo ? "Made-up figures: no PC is connected" : "Connected, end-to-end encrypted")
        case .connecting:
            SessionChip(symbol: nil, text: "Connecting…", palette: palette, dot: .yellow)
        case .failed:
            SessionChip(symbol: nil, text: "Reconnecting…", palette: palette, dot: .orange)
        default:
            SessionChip(symbol: nil, text: "Offline", palette: palette, dot: .secondary)
        }
    }

    private var rateMenu: some View {
        Menu {
            Picker("Updates", selection: Binding(get: { store.settings.every }, set: { store.settings.every = $0 })) {
                Text("Every second (live)").tag(1)
                Text("Every 2 seconds").tag(2)
                Text("Every 5 seconds (lightest)").tag(5)
            }
            .pickerStyle(.inline)
        } label: {
            SessionChip(symbol: "dot.radiowaves.left.and.right",
                        text: store.settings.every == 1 ? "Live" : "Every \(store.settings.every) s", palette: palette)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .focusable(false)
        .fixedSize()
        .help("How often the PC sends new figures")
    }
}

struct SessionChip: View {
    let symbol: String?
    let text: String
    let palette: SessionPalette
    var dot: Color?

    var body: some View {
        HStack(spacing: 6) {
            if let dot {
                Circle().fill(dot).frame(width: 7, height: 7)
                    .shadow(color: dot.opacity(0.8), radius: 4)
            }
            if let symbol { Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)) }
            Text(text).font(.system(size: 12, weight: .medium).monospacedDigit())
        }
        .foregroundStyle(palette.muted)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08)))
    }
}

struct SessionIconButton: View {
    let symbol: String
    let help: String
    let palette: SessionPalette
    var active = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 32, height: 28)
                .foregroundStyle(active ? palette.primary : palette.text.opacity(0.85))
                .background(Capsule().fill(Color.white.opacity(active ? 0.14 : (hovering ? 0.1 : 0.06))))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
        // Never the key view: it only looks selected while `active` (the customise panel is open).
        .focusable(false)
        .onHover { hovering = $0 }
        .help(help)
    }
}

// MARK: - Empty and connecting

private struct SessionEmptyState: View {
    let palette: SessionPalette
    private var link: LinkSession { .shared }

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "pc").font(.system(size: 46, weight: .light)).foregroundStyle(palette.primary)
            Text("No PC paired yet").font(.system(size: 24, weight: .semibold, design: .rounded))
            Text("Install Halcyon Link on your Windows PC and pair it, then join a session from here.")
                .foregroundStyle(palette.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 10) {
                Button("Pair a PC…") { WindowRouter.open(RemotePCWindow.sceneID) }
                    .buttonStyle(.borderedProminent)
                Button("Preview with a demo PC") { link.startDemo() }
                    .buttonStyle(.bordered)
            }
            .controlSize(.large)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SessionConnecting: View {
    let palette: SessionPalette
    private var link: LinkSession { .shared }

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            if case let .failed(message) = link.phase {
                Image(systemName: "wifi.exclamationmark").font(.system(size: 38)).foregroundStyle(palette.warm)
                Text(message).multilineTextAlignment(.center).frame(maxWidth: 460)
                Text("Retrying automatically.").font(.callout).foregroundStyle(palette.muted)
            } else {
                ProgressView().controlSize(.large)
                Text("Joining \(link.activePC?.name ?? "your PC")…")
                    .font(.system(size: 17, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.muted)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Grid

/// Places tiles of 1×1, 2×1, 1×2 and 2×2 cells in reading order, each in the first free
/// spot that fits, like a dense CSS grid.
enum SessionPacker {
    struct Placement {
        var column: Int
        var row: Int
        var columns: Int
        var rows: Int
    }

    static func pack(_ spans: [(Int, Int)], columns: Int) -> (placements: [Placement], rows: Int) {
        var taken: [[Bool]] = []
        var placements: [Placement] = []
        func free(_ c: Int, _ r: Int, _ w: Int, _ h: Int) -> Bool {
            guard c + w <= columns else { return false }
            for y in r..<(r + h) where y < taken.count {
                for x in c..<(c + w) where taken[y][x] { return false }
            }
            return true
        }
        for (w0, h) in spans {
            let w = min(w0, columns)
            var row = 0
            placing: while true {
                for col in 0..<columns where free(col, row, w, h) {
                    while taken.count < row + h { taken.append(Array(repeating: false, count: columns)) }
                    for y in row..<(row + h) { for x in col..<(col + w) { taken[y][x] = true } }
                    placements.append(Placement(column: col, row: row, columns: w, rows: h))
                    break placing
                }
                row += 1
            }
        }
        // Trailing empty rows don't count.
        while let last = taken.last, !last.contains(true) { taken.removeLast() }
        return (placements, taken.count)
    }
}

private struct SessionGrid: View {
    let tiles: [PCSessionSettings.Tile]
    let gap: CGFloat
    let palette: SessionPalette
    let settings: PCSessionSettings

    var body: some View {
        GeometryReader { geo in
            let columns = max(2, min(6, Int((geo.size.width + gap) / (290 + gap))))
            let packed = SessionPacker.pack(tiles.map(\.size.span), columns: columns)
            let rows = max(packed.rows, 1)
            let cellW = (geo.size.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
            // Fill the screen when the tiles fit; scroll when there are too many.
            let fit = (geo.size.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
            let cellH = min(max(fit, 160), 320)
            let total = cellH * CGFloat(rows) + gap * CGFloat(rows - 1)
            ScrollView(.vertical, showsIndicators: total > geo.size.height + 1) {
                ZStack(alignment: .topLeading) {
                    ForEach(cells(packed.placements)) { cell in
                        let place = cell.place
                        let w = cellW * CGFloat(place.columns) + gap * CGFloat(place.columns - 1)
                        let h = cellH * CGFloat(place.rows) + gap * CGFloat(place.rows - 1)
                        SessionTileView(kind: cell.id, size: cell.size, palette: palette, settings: settings)
                            .frame(width: w, height: h)
                            .offset(x: (cellW + gap) * CGFloat(place.column), y: (cellH + gap) * CGFloat(place.row))
                    }
                }
                .frame(width: geo.size.width, height: total, alignment: .topLeading)
            }
            .scrollDisabled(total <= geo.size.height + 1)
        }
    }

    private struct Cell: Identifiable {
        let id: PCSessionSettings.TileKind
        let size: PCSessionSettings.TileSize
        let place: SessionPacker.Placement
    }

    private func cells(_ placements: [SessionPacker.Placement]) -> [Cell] {
        zip(tiles, placements).map { Cell(id: $0.kind, size: $0.size, place: $1) }
    }
}
