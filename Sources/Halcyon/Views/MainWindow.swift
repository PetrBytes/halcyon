import AppKit
import FanControlCore
import HUDKit
import SwiftUI

/// Sidebar sections of the main window.
enum PaneGroup: String, CaseIterable, Identifiable {
    case fanControl, monitoring, tools, essentials, safety, app

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fanControl: return "Fan Control"
        case .monitoring: return "Monitoring"
        case .tools: return "Tools"
        case .essentials: return "Essentials"
        case .safety: return "Profiles and Safety"
        case .app: return "Halcyon"
        }
    }
}

/// Every page of the main window, fan pages and settings alike, in sidebar order.
enum SettingsPane: String, CaseIterable, Identifiable {
    case fans, curves, sensors
    case activity, widgets
    case keepAwake, clipboard, quickMenu, pcLink
    case general, appearance, menuBar
    case profiles, safety
    case updates, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fans: return "Fans"
        case .curves: return "Curves"
        case .sensors: return "Sensors"
        case .activity: return "Activity"
        case .keepAwake: return "Keep Awake"
        case .clipboard: return "Clipboard"
        case .quickMenu: return "Quick Menu"
        case .pcLink: return "PC Link"
        case .general: return "General"
        case .appearance: return "Appearance"
        case .menuBar: return "Menu Bar"
        case .widgets: return "Widgets"
        case .profiles: return "Profiles"
        case .safety: return "Safety and Alerts"
        case .updates: return "Updates"
        case .about: return "About and Helper"
        }
    }

    var symbol: String {
        switch self {
        case .fans: return "fanblades"
        case .curves: return "chart.xyaxis.line"
        case .sensors: return "thermometer.medium"
        case .activity: return "list.bullet.rectangle"
        case .keepAwake: return "sun.max"
        case .clipboard: return "doc.on.clipboard"
        case .quickMenu: return "rectangle.inset.topleft.filled"
        case .pcLink: return "pc"
        case .general: return "gearshape"
        case .appearance: return "paintpalette"
        case .menuBar: return "menubar.rectangle"
        case .widgets: return "square.grid.2x2"
        case .profiles: return "person.crop.rectangle.stack"
        case .safety: return "exclamationmark.shield"
        case .updates: return "arrow.down.circle"
        case .about: return "info.circle"
        }
    }

    var group: PaneGroup {
        switch self {
        case .fans, .curves, .sensors: return .fanControl
        case .activity, .widgets: return .monitoring
        case .keepAwake, .clipboard, .quickMenu, .pcLink: return .tools
        case .general, .appearance, .menuBar: return .essentials
        case .profiles, .safety: return .safety
        case .updates, .about: return .app
        }
    }

    /// Words a search should find this page by, besides its title.
    var keywords: [String] {
        switch self {
        case .fans: return ["fan", "speed", "rpm", "boost", "manual", "auto", "fixed"]
        case .curves: return ["curve", "graph", "hysteresis", "response", "smoothing", "mix"]
        case .sensors: return ["sensor", "temperature", "smc", "thermometer", "heat"]
        case .activity: return ["activity", "task manager", "process", "app", "cpu", "memory", "ram", "quit", "force quit"]
        case .general: return ["login", "startup", "launch", "unit", "celsius", "fahrenheit", "interval", "shortcut", "keyboard", "window"]
        case .appearance: return ["theme", "dark", "light", "auto", "accent", "colour", "color", "mode", "midnight", "halcyon", "stars", "twinkle"]
        case .menuBar: return ["menu bar", "dock", "icon", "panel", "tabs", "rpm", "system", "disks"]
        case .widgets: return ["overlay", "hud", "hotkey", "widget", "sticky", "note"]
        case .keepAwake: return ["awake", "sleep", "caffeinate", "caffeine", "insomnia", "display", "screen", "timer", "battery"]
        case .pcLink: return ["pc", "windows", "remote", "link", "pair", "mixer", "volume", "sound", "audio"]
        case .clipboard: return ["clipboard", "copy", "paste", "history", "control v", "pin"]
        case .quickMenu: return ["quick", "menu", "hot corner", "corner", "shortcut", "ask", "automation", "claude", "chatgpt", "siri", "shortcuts", "vpn", "focus"]
        case .profiles: return ["profile", "import", "export", "rename", "duplicate", "delete"]
        case .safety: return ["emergency", "alert", "notification", "overheat", "safety", "limit"]
        case .updates: return ["update", "version", "release", "download"]
        case .about: return ["helper", "about", "version", "uninstall", "install", "github", "license", "chip"]
        }
    }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return true }
        return title.localizedCaseInsensitiveContains(q) || keywords.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    /// ⌘1–⌘3 jump to the fan pages.
    static let shortcutPanes: [SettingsPane] = [.fans, .curves, .sensors]
}

/// The main window: a searchable, grouped sidebar on the left (the app's name and a live status
/// card on top, quick actions at the bottom), the selected page on the right.
struct MainWindow: View {
    static let sceneID = "main"

    @EnvironmentObject var model: AppModel
    @ObservedObject var nav: Navigator
    @State private var search = ""
    @AppStorage("sidebar.collapsedGroups") private var collapsedGroups = ""
    @AppStorage(ThemePreferences.themeKey) private var themeID = AppTheme.defaultID

    private var matchingPanes: [SettingsPane] { SettingsPane.allCases.filter { $0.matches(search) } }

    var body: some View {
        // Under a theme with its own canvas (Halcyon, Midnight) the sidebar and the title bar
        // show it too, instead of the system's grey sidebar and toolbar.
        let canvas = AppTheme.named(themeID).canvas != nil
        NavigationSplitView {
            // The actions sit below the list, not over it: rows scrolled under a see-through
            // footer showed through it.
            VStack(spacing: 0) {
                sidebarList
                SidebarQuickActions(nav: nav).padding(10)
            }
            .background {
                if canvas {
                    // The page's sky, a shade lighter so the columns still read as two.
                    Backdrop(twinkle: false).overlay(Color.white.opacity(0.025).ignoresSafeArea())
                }
            }
            .searchable(text: $search, placement: .sidebar, prompt: "Search settings")
            .onSubmit(of: .search) {
                if let first = matchingPanes.first { nav.go(first) }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } detail: {
            VStack(spacing: 0) {
                StatusBanners()
                // No transition or animation on purpose: the new page appears on the same
                // frame as the click, which is what makes the sidebar feel instant.
                page(nav.pane)
                    .navigationTitle(nav.pane.title)
                    .environment(\.pageSymbol, nav.pane.symbol)
            }
            // minHeight 0: the window decides the page's height. Without it, the page's own
            // minimum (worked out for a zero-width page, where wrapped text is very tall) could
            // make the split view taller than the window and push every page off screen.
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .buttonStyle(.premium)
            .themed()
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // A menu labelled with the active profile: a bare Picker here showed no text
                // on macOS 27.
                Menu {
                    Picker("Profile", selection: Binding(
                        get: { model.activeProfile.id },
                        set: { model.selectProfile($0) })) {
                        ForEach(model.library.profiles) { p in Text(p.name).tag(p.id) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    Divider()
                    Button("Manage Profiles…") { nav.go(.profiles) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "person.crop.rectangle.stack")
                        Text(model.activeProfile.name)
                    }
                }
                .help("Active profile")
            }
        }
        .toolbarBackground(canvas ? .hidden : .automatic, for: .windowToolbar)
        .themed(background: false)
        .frame(minWidth: 860, minHeight: 540)
        // Dock visibility is handled by AppDelegate.updateActivationPolicy (Settings › Menu Bar).
        .capturesOpenWindow()
    }

    private var sidebarList: some View {
        // No List selection: macOS draws a selected sidebar row in the system's accent colour,
        // whatever the theme. Each row draws its own highlight in the theme's accent instead.
        List {
            let panes = matchingPanes
            if search.isEmpty {
                Section {
                    SidebarIdentity()
                    SidebarStatusCard()
                }
            }
            ForEach(PaneGroup.allCases) { group in
                let members = panes.filter { $0.group == group }
                if !members.isEmpty {
                    Section(isExpanded: expanded(group)) {
                        ForEach(members) { pane in
                            SidebarRow(pane: pane, selected: nav.pane == pane) { nav.go(pane) }
                        }
                    } header: {
                        Text(group.title)
                    }
                }
            }
            if panes.isEmpty {
                Text("No pages match “\(search)”.").foregroundStyle(.secondary).font(.callout)
            }
        }
        .listStyle(.sidebar)
        .seeThroughUnderTheme()
    }

    @ViewBuilder private func page(_ pane: SettingsPane) -> some View {
        switch pane {
        case .fans: FansView()
        case .curves: CurvesView()
        case .sensors: SensorsView()
        case .activity: ActivityView()
        case .keepAwake: KeepAwakePane()
        case .clipboard: ClipboardPane()
        case .quickMenu: QuickMenuPane()
        case .pcLink: PCLinkPane()
        case .general: GeneralPane()
        case .appearance: AppearancePane()
        case .menuBar: MenuBarPane()
        case .widgets: WidgetsSettingsPane()
        case .profiles: ProfilesPane()
        case .safety: SafetyPane()
        case .updates: UpdatesPane()
        case .about: AboutPane()
        }
    }

    /// Sections can be folded; while searching, every section with a match stays open.
    private func expanded(_ group: PaneGroup) -> Binding<Bool> {
        Binding(
            get: { !search.isEmpty || !collapsedGroups.split(separator: ",").contains(Substring(group.rawValue)) },
            set: { open in
                var set = Set(collapsedGroups.split(separator: ",").map(String.init))
                if open { set.remove(group.rawValue) } else { set.insert(group.rawValue) }
                collapsedGroups = set.sorted().joined(separator: ",")
            })
    }
}

/// Which page the main window shows. Lives outside the window so menu commands
/// (⌘1–⌘3, ⌘,) and the menu bar panel can switch pages too.
@MainActor
final class Navigator: ObservableObject {
    @Published var pane: SettingsPane = SettingsPane.allCases.first {
        // HALCYON_START_PAGE=curves opens a given page first (handy for screenshots).
        $0.rawValue.lowercased() == ProcessInfo.processInfo.environment["HALCYON_START_PAGE"]?.lowercased()
    } ?? .fans

    /// Switches page without any animation.
    func go(_ p: SettingsPane) {
        guard pane != p else { return }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { pane = p }
    }
}

/// Warnings shown above every page: demo mode, missing helper, emergency, errors.
struct StatusBanners: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            UpdateBanner(updater: model.updater)
            if model.boostActive {
                HStack {
                    banner("Boost is on: every fan is at full speed.", symbol: "wind", color: .accentColor)
                    Button("Stop Boost") { model.toggleBoost() }.padding(.top, 10)
                }
            }
            if model.emergencyActive {
                banner("A sensor reached the emergency temperature. All controlled fans are at full speed.",
                       symbol: "exclamationmark.triangle.fill", color: Palette.critical)
            }
            if model.isMock {
                banner("Demo mode: these fans and sensors are simulated. Nothing on your Mac is changed.",
                       symbol: "theatermasks", color: Palette.warning)
            } else if !model.canControlFans {
                HStack {
                    banner("The fan control helper isn't installed (or needs an update). Temperatures are shown, but fan speeds can't be changed until you install it.",
                           symbol: "lock", color: Palette.warning)
                    if model.installHelper != nil {
                        Button(model.helperBusy ? "Installing…" : "Install Helper…") { model.runHelperInstall() }
                            .buttonStyle(.prominentPremium)
                            .disabled(model.helperBusy)
                            .padding(.top, 10)
                    }
                }
            }
            if let err = model.lastError {
                HStack {
                    banner(err, symbol: "exclamationmark.circle", color: Palette.warning)
                    Button("Dismiss") { model.clearError() }.padding(.top, 10)
                }
            }
        }
        .padding(.horizontal, Theme.pagePadding)
    }

    private func banner(_ text: String, symbol: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color)
            // No fixedSize here: measured at zero width it stacks one letter per line, and the
            // helper warning alone then asked for about 1,800 pt of height (the blank window).
            Text(text)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: Theme.smallRadius + 2, style: .continuous).fill(color.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius + 2, style: .continuous).strokeBorder(color.opacity(0.25), lineWidth: 1))
        .padding(.top, 10)
    }
}

/// "Version x is available" with an Install button. Shows nothing otherwise.
struct UpdateBanner: View {
    @ObservedObject var updater: Updater

    var body: some View {
        switch updater.state {
        case .available(let r):
            HStack {
                Label("Halcyon \(r.version) is available (you have \(updater.currentVersion)).",
                      systemImage: "arrow.down.circle")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Link("What's new", destination: r.pageURL)
                Button("Install and Relaunch") { updater.install(r) }.buttonStyle(.prominentPremium)
            }
            .font(.callout)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: Theme.smallRadius + 2, style: .continuous).fill(Color.accentColor.opacity(0.12)))
            .padding(.top, 10)
        case .installing(let msg):
            HStack {
                ProgressView().controlSize(.small)
                Text(msg)
                Spacer()
            }
            .font(.callout)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: Theme.smallRadius + 2, style: .continuous).fill(Color.accentColor.opacity(0.12)))
            .padding(.top, 10)
        default:
            EmptyView()
        }
    }
}

// MARK: - Sidebar

/// A page in the sidebar: its icon in the theme's accent, and a highlight in that accent while
/// it is the page shown.
struct SidebarRow: View {
    let pane: SettingsPane
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Label {
            Text(pane.title)
        } icon: {
            Image(systemName: pane.symbol)
                .foregroundStyle(selected ? Color.white : Color.accentColor)
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous)
                .fill(selected ? AnyShapeStyle(Color.accentColor.opacity(0.9))
                               : AnyShapeStyle(hovering ? Theme.hoverFill : Color.clear)))
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .onHover { h in withAnimation(Theme.hoverAnimation) { hovering = h } }
        .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Top of the sidebar: the app icon, name and version, like the account row at the top of
/// System Settings.
struct SidebarIdentity: View {
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text("Halcyon").font(.system(size: 17, weight: .bold, design: .rounded))
                Text(version.isEmpty ? "Fans and system" : "Version \(version)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Under it, a live status card: the CPU's temperature, the fans, and who is driving them.
struct SidebarStatusCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                let cpu = model.sensor(id: "virtual.cpu.max")?.celsius
                Text(Format.temp(cpu))
                    .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(cpu.map(temperatureColor) ?? Color.secondary)
                Text("CPU").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                stateTag
            }
            HStack(spacing: 6) {
                Image(systemName: "fanblades").foregroundStyle(.secondary)
                Text(fansLine).monospacedDigit()
            }
            .font(.caption)
            HStack(spacing: 6) {
                Circle().fill(model.isMock || model.canControlFans ? Palette.good : Palette.warning).frame(width: 7, height: 7)
                Text(model.isMock ? "Demo mode" : model.canControlFans ? "Helper connected" : "Helper not installed")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(CardSurface(cornerRadius: 12))
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var stateTag: some View {
        if model.emergencyActive {
            Tag(text: "Emergency", tint: Palette.critical)
        } else if model.boostActive {
            Tag(text: "Boost", tint: Brand.ember)
        } else if model.fans.contains(where: \.isManual) {
            Tag(text: "Your curves", tint: .accentColor)
        } else {
            Tag(text: "Auto", tint: .secondary)
        }
    }

    private var fansLine: String {
        guard let fastest = model.fans.map(\.currentRPM).max() else { return "No fans found" }
        let count = model.fans.count
        return "\(count) fan\(count == 1 ? "" : "s") · " + (fastest < 1 ? "stopped" : Format.rpm(fastest))
    }
}

/// Bottom of the sidebar: what people reach for most, one click each.
struct SidebarQuickActions: View {
    @EnvironmentObject var model: AppModel
    let nav: Navigator

    var body: some View {
        HStack(spacing: 8) {
            SidebarActionButton(title: model.boostActive ? "Stop" : "Boost", symbol: "wind",
                                isOn: model.boostActive, warm: true) { model.toggleBoost() }
                .disabled(!model.canControlFans && !model.boostActive)
                .help("Every fan at full speed until you stop it (⇧⌘B).")
            SidebarActionButton(title: "Awake", symbol: "sun.max", isOn: KeepAwake.shared.isActive) {
                KeepAwake.shared.toggle()
            }
            .help("Keep Awake: stop the Mac from sleeping on its own.")
            SidebarActionButton(title: "Widgets", symbol: "square.grid.2x2", isOn: HUDController.shared.isVisible) {
                if HUDStore.shared.settings.isEnabled { HUDController.shared.toggle() } else { nav.go(.widgets) }
            }
            .help("Show or hide the floating widgets.")
        }
    }
}

/// A square button with a symbol over a short label; filled while its feature is on.
struct SidebarActionButton: View {
    let title: String
    let symbol: String
    let isOn: Bool
    var warm = false
    let action: () -> Void
    @Environment(\.appTheme) private var theme
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .symbolVariant(isOn ? .fill : .none)
                Text(title).font(.caption2.weight(.semibold))
            }
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isOn ? Color.white.opacity(0.22) : Theme.border, lineWidth: isOn ? 0.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.45)
        .onHover { h in withAnimation(Theme.hoverAnimation) { hovering = h && enabled } }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var fill: AnyShapeStyle {
        if isOn {
            return warm ? theme.warmFill : theme.chipFill
        }
        return AnyShapeStyle(hovering ? Theme.hoverFill.opacity(1.8) : Theme.hoverFill)
    }
}
