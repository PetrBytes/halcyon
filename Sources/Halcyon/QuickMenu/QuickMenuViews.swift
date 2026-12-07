import AppKit
import HUDKit
import SwiftUI

/// The quick menu's content: switches for what you turn on and off most, your pinned
/// Shortcuts, and a box to ask for something in plain words.
struct QuickMenuView: View {
    @Bindable var menu: QuickMenu
    @ObservedObject var model: AppModel
    @AppStorage(QuickMenu.Keys.engine) private var engineID = AskEngine.claude.rawValue
    @AppStorage(QuickMenu.Keys.pinnedShortcuts) private var pinnedText = ""
    @Environment(\.branded) private var branded
    @FocusState private var askFocused: Bool
    @State private var runningShortcut: String?
    @State private var shortcutProblem: String?

    private var engine: AskEngine { AskEngine(rawValue: engineID) ?? .claude }
    private var pinned: [String] { pinnedText.split(separator: "\n").map(String.init).filter { !$0.isEmpty } }
    private var warp: WarpVPN { .shared }
    private var focus: FocusTimer { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            switches
            if !pinned.isEmpty { shortcuts }
            askBox
            answer
        }
        .padding(14)
        .frame(width: 344)
        .background { if branded { Backdrop(twinkle: false) } }
        .task { await warp.refresh() }
        .onAppear { askFocused = true }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 22, height: 22)
            Text("Halcyon").font(.system(size: 14, weight: .bold, design: .rounded))
            Spacer()
            Button {
                menu.perform { AppDelegate.show(.quickMenu) }
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Quick menu settings")
        }
    }

    // MARK: Switches

    private var switches: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            QuickTile(title: "Keep Awake", symbol: "sun.max", isOn: KeepAwake.shared.isActive) {
                KeepAwake.shared.toggle()
            }
            QuickTile(title: model.boostActive ? "Boosting" : "Boost", symbol: "wind", isOn: model.boostActive, warm: true) {
                model.toggleBoost()
            }
            .disabled(!model.canControlFans && !model.boostActive)
            QuickTile(title: "Widgets", symbol: "square.grid.2x2", isOn: HUDController.shared.isVisible) {
                HUDController.shared.toggle()
            }
            QuickTile(title: focus.isRunning ? "Focusing" : "Focus", symbol: "timer", isOn: focus.isRunning,
                      detail: focus.isRunning ? focusLeft : "\(FocusTimer.minutes) min", warm: true) {
                focus.toggle()
            }
            QuickTile(title: "Clipboard", symbol: "doc.on.clipboard", isOn: false) {
                menu.perform { ClipboardPanel.shared.open() }
            }
            if warp.isInstalled {
                QuickTile(title: "WARP", symbol: "network.badge.shield.half.filled", isOn: warp.isConnected,
                          detail: warp.isBusy ? "…" : warp.isConnected ? "On" : "Off") {
                    Task { await warp.toggle() }
                }
                .disabled(warp.isBusy)
                .help(warp.problem ?? "Cloudflare WARP")
            } else {
                QuickTile(title: "Activity", symbol: "list.bullet.rectangle", isOn: false) {
                    menu.perform { AppDelegate.show(.activity) }
                }
            }
        }
    }

    private var focusLeft: String {
        "\(Int((focus.remaining() / 60).rounded(.up))) min left"
    }

    // MARK: Shortcuts

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Shortcuts").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            FlowRow(spacing: 6) {
                ForEach(pinned, id: \.self) { name in
                    Button {
                        run(name)
                    } label: {
                        HStack(spacing: 5) {
                            if runningShortcut == name {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "play.fill").font(.system(size: 8))
                            }
                            Text(name).lineLimit(1)
                        }
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(runningShortcut != nil)
                }
            }
            if let shortcutProblem {
                Text(shortcutProblem).font(.caption).foregroundStyle(.orange).lineLimit(3)
            }
        }
    }

    private func run(_ name: String) {
        runningShortcut = name
        shortcutProblem = nil
        Task {
            let result = await ShortcutsLibrary.run(name)
            runningShortcut = nil
            if result.succeeded {
                menu.close()
            } else {
                shortcutProblem = result.message.isEmpty ? "\(name) didn't finish." : result.message
            }
        }
    }

    // MARK: Ask

    private var askBox: some View {
        HStack(spacing: 8) {
            Menu {
                Picker("Ask", selection: $engineID) {
                    ForEach(AskEngine.allCases) { e in
                        Label(e.title, systemImage: e.symbol).tag(e.rawValue)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: engine.symbol)
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Ask with \(engine.title)")
            TextField(engine.placeholder, text: $menu.askText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($askFocused)
                .onSubmit { menu.ask() }
                .disabled(menu.askState == .running)
            Button {
                menu.ask()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(menu.askText.isEmpty ? AnyShapeStyle(Color.secondary.opacity(0.4))
                                                                      : branded ? AnyShapeStyle(Brand.emberGradient)
                                                                                : AnyShapeStyle(Color.accentColor)))
            }
            .buttonStyle(.plain)
            .disabled(menu.askText.trimmingCharacters(in: .whitespaces).isEmpty || menu.askState == .running)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
    }

    @ViewBuilder private var answer: some View {
        switch menu.askState {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Asking \(engine.title)…").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Stop") { menu.cancelAsk() }.controlSize(.small)
            }
        case .answer(let text):
            VStack(alignment: .leading, spacing: 8) {
                ScrollView {
                    Text(text)
                        .font(.system(size: 13))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                HStack {
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                    Spacer()
                    Button("Done") { menu.dismissAnswer() }
                }
                .controlSize(.small)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
        case .failed(let message):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(message).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                Button("OK") { menu.dismissAnswer() }.controlSize(.small)
            }
        }
    }
}

/// A square switch in the quick menu: a symbol over a short label, filled while on.
struct QuickTile: View {
    let title: String
    let symbol: String
    let isOn: Bool
    var detail: String?
    var warm = false
    let action: () -> Void
    @Environment(\.branded) private var branded
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .symbolVariant(isOn ? .fill : .none)
                    .frame(height: 20)
                Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                if let detail {
                    Text(detail).font(.system(size: 10)).opacity(0.75).lineLimit(1)
                }
            }
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 62)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isOn ? Color.white.opacity(0.22) : Color.primary.opacity(0.1), lineWidth: isOn ? 0.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.45)
        .onHover { hovering = $0 && enabled }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var fill: AnyShapeStyle {
        if isOn {
            if branded { return warm ? AnyShapeStyle(Brand.emberGradient) : AnyShapeStyle(Brand.wingGradient) }
            return AnyShapeStyle(warm ? Color.orange : Color.accentColor)
        }
        return AnyShapeStyle(Color.primary.opacity(hovering ? 0.12 : 0.07))
    }
}

/// Lays its children out left to right, wrapping onto new lines.
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += line + spacing
                x = 0
                line = 0
            }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(width, widest), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += line + spacing
                x = bounds.minX
                line = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

// MARK: - Settings › Quick Menu

struct QuickMenuPane: View {
    @AppStorage(QuickMenu.Keys.cornerEnabled) private var cornerEnabled = false
    @AppStorage(QuickMenu.Keys.corner) private var cornerID = ScreenCorner.bottomLeft.rawValue
    @AppStorage(QuickMenu.Keys.delay) private var delay = 250
    @AppStorage(QuickMenu.Keys.shortcutEnabled) private var shortcutEnabled = false
    @AppStorage(QuickMenu.Keys.shortcut) private var shortcutData = Data()
    @AppStorage(QuickMenu.Keys.engine) private var engineID = AskEngine.claude.rawValue
    @AppStorage(QuickMenu.Keys.askShortcut) private var askShortcut = ""
    @AppStorage(QuickMenu.Keys.claudeCodeArguments) private var claudeArguments = ""
    @AppStorage(QuickMenu.Keys.pinnedShortcuts) private var pinnedText = ""
    @AppStorage(FocusTimer.Keys.minutes) private var focusMinutes = 25
    @State private var library: [String] = []

    private var corner: ScreenCorner { ScreenCorner(rawValue: cornerID) ?? .bottomLeft }
    private var engine: AskEngine { AskEngine(rawValue: engineID) ?? .claude }
    private var pinned: [String] { pinnedText.split(separator: "\n").map(String.init).filter { !$0.isEmpty } }

    var body: some View {
        SettingsPage(title: "Quick Menu",
                     subtitle: "Switches, your Shortcuts and a box to ask for anything, one move of the pointer away.") {
            SettingsCard(title: "Open it") {
                SettingsRow(symbol: "rectangle.inset.topleft.filled", title: "Hot corner",
                            subtitle: "Rest the pointer in a corner of the screen to open the quick menu.") {
                    RowSwitch(title: "Hot corner", isOn: $cornerEnabled)
                }
                SettingsDivider()
                SettingsRow(symbol: "arrow.down.left.square", title: "Corner") {
                    Picker("Corner", selection: $cornerID) {
                        ForEach(ScreenCorner.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .disabled(!cornerEnabled)
                SettingsDivider()
                SettingsRow(symbol: "hourglass", title: "Wait before opening",
                            subtitle: "A short wait keeps it from opening when the pointer only passes by.") {
                    Picker("Wait", selection: $delay) {
                        ForEach(QuickMenu.delays, id: \.self) { ms in
                            Text(ms == 0 ? "No wait" : ms < 1000 ? "\(ms) ms" : "1 second").tag(ms)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .disabled(!cornerEnabled)
                if cornerEnabled, corner.hasSystemAction {
                    RowNote(text: "macOS also does something in this corner (System Settings › Desktop & Dock › Hot Corners). Both will happen: pick another corner, or clear that one.",
                            tint: .orange, symbol: "exclamationmark.triangle")
                }
                SettingsDivider()
                SettingsRow(symbol: "keyboard", title: "Shortcut",
                            subtitle: "⌃⌥Space by default. It opens the quick menu next to the pointer.") {
                    HStack(spacing: 8) {
                        HotKeyRecorder(combo: Binding(get: { QuickMenu.decode(shortcutData) },
                                                      set: { shortcutData = QuickMenu.encode($0) }))
                            .disabled(!shortcutEnabled)
                        RowSwitch(title: "Quick menu shortcut", isOn: $shortcutEnabled)
                    }
                }
                if shortcutEnabled, let refused = QuickMenu.shared.hotKey.refusedCombo {
                    RowNote(text: "macOS refused \(refused.display). Another app probably uses it: pick another.",
                            tint: .orange, symbol: "exclamationmark.triangle")
                }
            }

            SettingsCard(title: "Ask", footer: engine.summary) {
                SettingsRow(symbol: engine.symbol, title: "Ask with") {
                    Picker("Ask with", selection: $engineID) {
                        ForEach(AskEngine.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if engine == .shortcut {
                    SettingsDivider()
                    SettingsRow(symbol: "square.2.layers.3d", title: "Shortcut to ask",
                                subtitle: "It gets your words as its input. What it returns shows in the menu.") {
                        Picker("Shortcut", selection: $askShortcut) {
                            Text("Choose…").tag("")
                            ForEach(library, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 220)
                    }
                }
                if engine == .claudeCode {
                    SettingsDivider()
                    SettingsRow(symbol: "terminal", title: "Extra arguments",
                                subtitle: "Passed to claude after -p, e.g. --model or --allowedTools. Leave empty if unsure.") {
                        TextField("None", text: $claudeArguments)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 220)
                    }
                }
            }

            SettingsCard(title: "Shortcuts in the menu",
                         footer: "Pinned Shortcuts get a button in the quick menu. Make them in the Shortcuts app.") {
                if pinned.isEmpty {
                    Text("None pinned yet.").foregroundStyle(.secondary).padding(.vertical, 4)
                }
                ForEach(Array(pinned.enumerated()), id: \.element) { index, name in
                    if index > 0 { SettingsDivider() }
                    SettingsRow(symbol: "square.2.layers.3d", title: name) {
                        Button {
                            pinnedText = pinned.filter { $0 != name }.joined(separator: "\n")
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Unpin")
                    }
                }
                SettingsDivider()
                HStack {
                    Menu("Pin a Shortcut") {
                        ForEach(library.filter { !pinned.contains($0) }, id: \.self) { name in
                            Button(name) { pinnedText = (pinned + [name]).joined(separator: "\n") }
                        }
                        if library.isEmpty { Text("No Shortcuts found") }
                    }
                    .fixedSize()
                    Spacer()
                    Button("Open Shortcuts") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Shortcuts.app"))
                    }
                }
                .padding(.top, 4)
            }

            SettingsCard(title: "Focus timer") {
                SettingsRow(symbol: "timer", title: "Session length",
                            subtitle: "The Focus switch starts a session; a notification says when it's over.") {
                    Picker("Length", selection: $focusMinutes) {
                        ForEach(FocusTimer.choices, id: \.self) { Text("\($0) minutes").tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }

            SettingsCard(title: "VPN", footer: "Halcyon switches Cloudflare WARP with its own warp-cli tool. Nothing runs until the quick menu opens.") {
                SettingsRow(symbol: "network.badge.shield.half.filled",
                            title: WarpVPN.shared.isInstalled ? "Cloudflare WARP is installed" : "Cloudflare WARP isn't installed",
                            subtitle: WarpVPN.shared.isInstalled ? (WarpVPN.shared.isConnected ? "Connected now." : "Not connected now.")
                                                                 : "Install the free WARP app to get a VPN switch in the quick menu.",
                            tint: WarpVPN.shared.isInstalled ? .green : .secondary) {
                    if !WarpVPN.shared.isInstalled {
                        Button("Get WARP") {
                            if let url = URL(string: "https://one.one.one.one/") { NSWorkspace.shared.open(url) }
                        }
                    }
                }
            }
        }
        .task {
            library = await ShortcutsLibrary.names()
            await WarpVPN.shared.refresh()
        }
    }
}
