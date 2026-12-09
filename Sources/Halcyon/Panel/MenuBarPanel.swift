import AppKit
import SwiftUI
import SystemMetrics

/// The text/icon shown in the macOS menu bar. While Keep Awake is on, a sun takes the icon's
/// place (one image and one text: the menu bar shows no more than that).
struct MenuBarLabel: View {
    @ObservedObject var state: MenuBarState
    @AppStorage(AppPreferences.menuBarShowsRPMKey) private var showRPM = false
    @AppStorage(Format.fahrenheitKey) private var fahrenheit = false
    @AppStorage(KeepAwake.Keys.menuBarIndicator) private var awakeIndicator = true

    var body: some View {
        let _ = { Format.fahrenheit = fahrenheit }()
        HStack(spacing: 4) {
            if awakeIndicator && KeepAwake.shared.isActive {
                Image(systemName: "sun.max.fill")
            } else {
                Image(nsImage: BrandGlyph.menuBar)
            }
            Text(labelText)
        }
    }

    private var labelText: String {
        var parts = [state.temperature.map(Format.degrees) ?? "--"]
        if showRPM, let rpm = state.rpm { parts.append("\(rpm)") }
        return parts.joined(separator: " ")
    }
}

/// The tabs across the top of the menu bar panel. Fans is always there; the others can be
/// hidden in Settings › Menu Bar.
enum PanelTab: String, CaseIterable, Identifiable {
    case fans, system, disks, awake

    static let selectedKey = "panel.tab"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fans: return "Fans"
        case .system: return "System"
        case .disks: return "Disks"
        case .awake: return "Keep Awake"
        }
    }

    var symbol: String {
        switch self {
        case .fans: return "fanblades"
        case .system: return "cpu"
        case .disks: return "internaldrive"
        case .awake: return "sun.max"
        }
    }

    /// UserDefaults key (Bool, default true) for showing the tab. Nil: always shown.
    var shownKey: String? { self == .fans ? nil : "panel.tab.\(rawValue).shown" }

    static var visible: [PanelTab] {
        allCases.filter { tab in
            guard let key = tab.shownKey else { return true }
            return UserDefaults.standard.object(forKey: key) as? Bool ?? true
        }
    }
}

/// The window that opens from the menu bar icon: an icon tab strip over one tab's modules,
/// with Settings and Quit at the bottom.
///
/// Cost control: only the selected tab exists, and its monitors sample only while the panel
/// is open (`PanelPresence`), so a closed panel uses no CPU at all. It counts as open for
/// `linger` after closing, so opening it again right away (or clicking the menu bar icon over
/// and over) doesn't restart every monitor and redraw the tab from empty each time.
///
/// SwiftUI builds this view at launch, long before the panel first opens, keeps it after the
/// panel closes, and doesn't update it while closed. So the open state comes from the window
/// itself (`WindowVisibilityReader`) and goes straight to the model and the monitors.
struct MenuBarPanel: View {
    static let linger: Duration = .seconds(2)
    /// The panel's window is on screen right now (no linger). For the debug scenarios.
    @MainActor static private(set) var isOnScreen = false

    /// Not observed on purpose: the panel frame shouldn't re-render on every fan update.
    let model: AppModel
    @AppStorage(PanelTab.selectedKey) private var selectedRaw = PanelTab.fans.rawValue
    @AppStorage("panel.tab.system.shown") private var showSystemTab = true
    @AppStorage("panel.tab.disks.shown") private var showDisksTab = true
    @AppStorage("panel.tab.awake.shown") private var showAwakeTab = true
    @State private var contentHeight: CGFloat = 320
    @State private var closing: Task<Void, Never>?

    private var tabs: [PanelTab] {
        PanelTab.allCases.filter { tab in
            switch tab {
            case .fans: return true
            case .system: return showSystemTab
            case .disks: return showDisksTab
            case .awake: return showAwakeTab
            }
        }
    }

    private var selected: PanelTab {
        let tab = PanelTab(rawValue: selectedRaw) ?? .fans
        return tabs.contains(tab) ? tab : .fans
    }

    private var maxScrollHeight: CGFloat {
        max(280, (NSScreen.main?.visibleFrame.height ?? 900) - 200)
    }

    var body: some View {
        VStack(spacing: 10) {
            PanelUpdateCallout(updater: model.updater)
            PanelTabStrip(tabs: tabs, selection: Binding(get: { selected }, set: { selectedRaw = $0.rawValue }))
            HStack {
                Text(selected.title.uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Spacer()
                PanelTabOptions(tab: selected)
            }
            .padding(.horizontal, 4)

            ScrollView(.vertical) {
                Group {
                    switch selected {
                    case .fans: FansTab()
                    case .system: SystemTab()
                    case .disks: DisksTab()
                    case .awake: AwakeTab()
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(contentHeight, 40), maxScrollHeight))

            PanelFooter()
        }
        .padding(12)
        .frame(width: 344)
        // The theme's canvas (Halcyon's night sky, Midnight's indigo), with the stars kept still: the panel opens and closes
        // too often for anything in it to move.
        .background { Backdrop(twinkle: false) }
        .buttonStyle(.premium)
        .background(WindowVisibilityReader(instant: true) { visible in
            Self.isOnScreen = visible
            DebugHooks.log("menu bar panel \(visible ? "on screen" : "off screen")")
            closing?.cancel()
            closing = nil
            if visible {
                setOpen(true)
            } else if PanelPresence.isOpen {
                closing = Task { @MainActor in
                    try? await Task.sleep(for: Self.linger)
                    guard !Task.isCancelled else { return }
                    setOpen(false)
                }
            }
        })
    }

    private func setOpen(_ open: Bool) {
        PanelPresence.set(open)
        model.popoverVisible = open
    }
}

/// Icon buttons for the tabs. Selection happens on mouse-down, so switching feels instant.
struct PanelTabStrip: View {
    let tabs: [PanelTab]
    @Binding var selection: PanelTab
    @State private var hovered: PanelTab?

    var body: some View {
        HStack(spacing: 4) {
            ForEach(tabs) { tab in
                let isSelected = tab == selection
                Image(systemName: tab.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .symbolVariant(isSelected ? .fill : .none)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.16) : hovered == tab ? Theme.hoverFill : .clear))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor.opacity(0.5) : .clear, lineWidth: 1))
                    .contentShape(Rectangle())
                    .onHover { inside in hovered = inside ? tab : (hovered == tab ? nil : hovered) }
                    .gesture(DragGesture(minimumDistance: 0).onChanged { _ in
                        if selection != tab { selection = tab }
                    })
                    .help(tab.title)
                    .accessibilityElement()
                    .accessibilityLabel(tab.title)
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { selection = tab }
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
    }
}

/// The "customize" menu next to the tab title: which modules the tab shows.
struct PanelTabOptions: View {
    let tab: PanelTab
    @AppStorage(PanelKeys.fansTemperatures) private var fansTemperatures = true
    @AppStorage(PanelKeys.systemTemperatures) private var systemTemperatures = true
    @AppStorage(PanelKeys.systemCores) private var systemCores = true
    @AppStorage(PanelKeys.systemApps) private var systemApps = true
    @AppStorage(PanelKeys.systemGPU) private var systemGPU = true
    @AppStorage(PanelKeys.systemMemory) private var systemMemory = true
    @AppStorage(PanelKeys.systemUptime) private var systemUptime = true
    @AppStorage(PanelKeys.disksActivity) private var disksActivity = true
    @AppStorage(PanelKeys.disksHealth) private var disksHealth = true
    @AppStorage(PanelKeys.disksTools) private var disksTools = true
    @AppStorage(KeepAwake.Keys.keepDisplayOn) private var keepDisplayOn = true
    @AppStorage(KeepAwake.Keys.lidClosed) private var lidClosed = false
    @AppStorage(KeepAwake.Keys.menuBarIndicator) private var awakeIndicator = true

    var body: some View {
        PanelOptionsMenu {
            switch tab {
            case .fans:
                Toggle("Temperatures", isOn: $fansTemperatures)
            case .system:
                Toggle("Temperatures", isOn: $systemTemperatures)
                Toggle("Per-core usage", isOn: $systemCores)
                Toggle("Apps using CPU", isOn: $systemApps)
                Toggle("GPU", isOn: $systemGPU)
                Toggle("Memory", isOn: $systemMemory)
                Toggle("Uptime", isOn: $systemUptime)
            case .disks:
                Toggle("Live activity", isOn: $disksActivity)
                Toggle("Drive health (SMART)", isOn: $disksHealth)
                Toggle("Tools", isOn: $disksTools)
            case .awake:
                Toggle("Keep the display on", isOn: $keepDisplayOn)
                Toggle("Stay awake with the lid closed", isOn: $lidClosed)
                Toggle("Sun in the menu bar while on", isOn: $awakeIndicator)
            }
        }
    }
}

/// UserDefaults keys for what each panel tab shows (all default to on).
enum PanelKeys {
    static let fansTemperatures = "panel.fans.temperatures"
    static let systemTemperatures = "panel.system.temperatures"
    static let systemCores = "panel.system.cores"
    static let systemApps = "panel.system.apps"
    static let systemGPU = "panel.system.gpu"
    static let systemMemory = "panel.system.memory"
    static let systemUptime = "panel.system.uptime"
    static let disksActivity = "panel.disks.activity"
    static let disksHealth = "panel.disks.health"
    static let disksTools = "panel.disks.tools"
}

struct PanelFooter: View {
    var body: some View {
        HStack(spacing: 8) {
            Button {
                AppDelegate.show(.general)
            } label: {
                Label("Settings", systemImage: "gearshape").frame(maxWidth: .infinity)
            }
            .keyboardShortcut(",", modifiers: .command)
            Button {
                NSApp.terminate(nil)
            } label: {
                Label("Quit", systemImage: "power").frame(maxWidth: .infinity)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        .controlSize(.large)
    }
}

/// Accent banner at the top of the panel when a new version is out.
struct PanelUpdateCallout: View {
    @ObservedObject var updater: Updater

    var body: some View {
        switch updater.state {
        case .available(let release):
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 22))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Update available").font(.callout.weight(.semibold))
                    Text("Version \(release.version)").font(.caption).opacity(0.85)
                }
                Spacer()
                Button("Update") { updater.install(release) }
                    .buttonStyle(CalloutButtonStyle())
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.accentColor.gradient))
        case .installing(let message):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(message).font(.callout)
                Spacer()
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.accentColor.opacity(0.12)))
        default:
            EmptyView()
        }
    }
}

/// White pill button for use on an accent background.
private struct CalloutButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 14).padding(.vertical, 5)
            .background(Capsule().fill(.white.opacity(configuration.isPressed ? 0.8 : 1)))
    }
}
