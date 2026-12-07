import AppKit
import FanControlCore
import SwiftUI

/// App entry point. Two scenes:
///  - a menu bar item (always there) with a compact status popover,
///  - the main window with the full fan / curve / sensor / settings UI.
@main
struct MacFanControlApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Mac Fan Control", id: MainWindow.sceneID) {
            MainWindow()
                .environmentObject(appDelegate.model)
        }
        .defaultSize(width: 980, height: 640)

        MenuBarExtra {
            MenuBarView()
                .environmentObject(appDelegate.model)
        } label: {
            MenuBarLabel()
                .environmentObject(appDelegate.model)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Owns the model and handles launch / quit.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor lazy var model: AppModel = {
        let made = ServiceFactory.make()
        return AppModel(service: made.service, isMock: made.isMock,
                        installHelper: made.installHelper, uninstallHelper: made.uninstallHelper,
                        startupMessage: made.startupMessage)
    }()

    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        // SwiftUI opens the main window at launch. Close it again if the user prefers
        // to start in the menu bar only (e.g. when launched at login).
        if !AppPreferences.showWindowAtLaunch {
            DispatchQueue.main.async {
                for window in NSApp.windows where window.identifier?.rawValue.contains(MainWindow.sceneID) == true {
                    window.close()
                }
            }
        }
    }

    @MainActor
    func applicationWillTerminate(_ notification: Notification) {
        // Always give fans back to macOS when we quit.
        model.shutdown()
    }

    /// Closing the window keeps the app running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// Small UserDefaults-backed preferences that are about the app, not about fan profiles.
enum AppPreferences {
    static let showWindowAtLaunchKey = "showWindowAtLaunch"
    static let menuBarShowsRPMKey = "menuBarShowsRPM"

    static var showWindowAtLaunch: Bool {
        UserDefaults.standard.object(forKey: showWindowAtLaunchKey) as? Bool ?? true
    }
}
