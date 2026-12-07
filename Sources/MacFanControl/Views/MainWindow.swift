import AppKit
import FanControlCore
import SwiftUI

/// The main window: a sidebar on the left, the selected page on the right.
struct MainWindow: View {
    static let sceneID = "main"

    enum Page: String, CaseIterable, Identifiable {
        case fans = "Fans"
        case curves = "Curves"
        case sensors = "Sensors"
        case settings = "Settings"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .fans: return "fanblades"
            case .curves: return "chart.xyaxis.line"
            case .sensors: return "thermometer.medium"
            case .settings: return "gearshape"
            }
        }
    }

    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    // MACFANCONTROL_START_PAGE=curves opens a given page first (handy for screenshots).
    @State private var page: Page? = Page.allCases.first {
        $0.rawValue.lowercased() == ProcessInfo.processInfo.environment["MACFANCONTROL_START_PAGE"]
    } ?? .fans

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Page.allCases) { p in SidebarRow(page: p, selection: $page) }
                Spacer()
                SidebarFooter()
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            VStack(spacing: 0) {
                StatusBanners()
                Group {
                    switch page ?? .fans {
                    case .fans: FansView()
                    case .curves: CurvesView()
                    case .sensors: SensorsView()
                    case .settings: SettingsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
                .id(page)
            }
            .animation(.easeOut(duration: 0.15), value: page)
            .buttonStyle(.premium)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Picker("Profile", selection: Binding(
                    get: { model.activeProfile.id },
                    set: { model.selectProfile($0) })) {
                    ForEach(model.library.profiles) { p in Text(p.name).tag(p.id) }
                }
                .frame(minWidth: 160)
                .help("Active profile")
            }
        }
        .frame(minWidth: 820, minHeight: 520)
        // Dock visibility is handled by AppDelegate.updateActivationPolicy (Settings › Menu bar and Dock).
        .onAppear {
            let open = openWindow
            AppDelegate.openMainWindowAction = { open(id: MainWindow.sceneID) }
        }
    }
}

/// Warnings shown above every page: demo mode, missing helper, emergency, errors.
struct StatusBanners: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            UpdateBanner(updater: model.updater)
            if model.emergencyActive {
                banner("A sensor reached the emergency temperature. All controlled fans are at full speed.",
                       symbol: "exclamationmark.triangle.fill", color: .red)
            }
            if model.isMock {
                banner("Demo mode: these fans and sensors are simulated. Nothing on your Mac is changed.",
                       symbol: "theatermasks", color: .orange)
            } else if !model.canControlFans {
                HStack {
                    banner("The fan control helper isn't installed (or needs an update). Temperatures are shown, but fan speeds can't be changed until you install it.",
                           symbol: "lock", color: .orange)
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
                    banner(err, symbol: "exclamationmark.circle", color: .orange)
                    Button("Dismiss") { model.clearError() }.padding(.top, 10)
                }
            }
        }
        .padding(.horizontal, Theme.pagePadding)
    }

    private func banner(_ text: String, symbol: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).fixedSize(horizontal: false, vertical: true)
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
                Label("Mac Fan Control \(r.version) is available (you have \(updater.currentVersion)).",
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

/// Sidebar item with a Windows 11 / macOS style rounded highlight: soft on hover,
/// accent-tinted when selected, with a small accent bar marking the current page.
struct SidebarRow: View {
    let page: MainWindow.Page
    @Binding var selection: MainWindow.Page?
    @State private var hovering = false

    var body: some View {
        let selected = (selection ?? .fans) == page
        HStack(spacing: 10) {
            Image(systemName: page.symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                .frame(width: 20)
            Text(page.rawValue).font(.body.weight(selected ? .semibold : .regular))
            Spacer()
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.14) : hovering ? Theme.hoverFill : .clear)
        )
        .overlay(alignment: .leading) {
            if selected {
                Capsule().fill(Color.accentColor).frame(width: 3, height: 16).offset(x: 1)
            }
        }
        .contentShape(Rectangle())
        .onHover { h in withAnimation(Theme.hoverAnimation) { hovering = h } }
        .onTapGesture { selection = page }
        .animation(Theme.hoverAnimation, value: selected)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(page.rawValue)
    }
}

/// Bottom of the sidebar: hottest temperature and helper status at a glance.
struct SidebarFooter: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let hot = model.sensor(id: "virtual.cpu.max")?.celsius {
                HStack(spacing: 6) {
                    Image(systemName: "thermometer.medium").foregroundStyle(temperatureColor(hot))
                    Text("CPU \(Format.temp(hot))").monospacedDigit()
                }
            }
            HStack(spacing: 6) {
                Circle().fill(model.canControlFans ? Color.green : Color.orange).frame(width: 7, height: 7)
                Text(model.canControlFans ? "Helper connected" : "Helper not installed")
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).fill(Theme.hoverFill))
    }
}
