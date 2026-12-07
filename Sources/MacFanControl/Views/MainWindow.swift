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
    // MACFANCONTROL_START_PAGE=curves opens a given page first (handy for screenshots).
    @State private var page: Page? = Page.allCases.first {
        $0.rawValue.lowercased() == ProcessInfo.processInfo.environment["MACFANCONTROL_START_PAGE"]
    } ?? .fans

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: $page) { p in
                Label(p.rawValue, systemImage: p.symbol).tag(p)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180)
        } detail: {
            VStack(spacing: 0) {
                StatusBanners()
                switch page ?? .fans {
                case .fans: FansView()
                case .curves: CurvesView()
                case .sensors: SensorsView()
                case .settings: SettingsView()
                }
            }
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
                            .disabled(model.helperBusy)
                            .padding(.trailing, 12)
                    }
                }
            }
            if let err = model.lastError {
                HStack {
                    banner(err, symbol: "exclamationmark.circle", color: .orange)
                    Button("Dismiss") { model.clearError() }.padding(.trailing, 12)
                }
            }
        }
    }

    private func banner(_ text: String, symbol: String, color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(color.opacity(0.15))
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
                Button("Install and Relaunch") { updater.install(r) }
            }
            .font(.callout)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.accentColor.opacity(0.15))
        case .installing(let msg):
            HStack {
                ProgressView().controlSize(.small)
                Text(msg)
                Spacer()
            }
            .font(.callout)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.accentColor.opacity(0.15))
        default:
            EmptyView()
        }
    }
}
