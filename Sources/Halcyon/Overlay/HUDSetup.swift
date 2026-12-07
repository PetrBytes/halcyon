import HUDKit
import Integrations
import SwiftUI

/// Wires the widget HUD into the app: registers the built-in widgets and hands the HUD the
/// app's model. Called once from AppDelegate at launch.
@MainActor
enum HUDSetup {
    static func start(model: AppModel) {
        let registry = WidgetRegistry.shared
        registry.register(SystemWidget.self)
        registry.register(FansWidget.self)
        registry.register(ProcessesWidget.self)
        for n in 1...StickyNote.count { registry.register(StickyNote.kind(n)) }
        registry.register(IntegrationWidgets.all)   // Claude, Dev Tasks, Downloads, …

        let hud = HUDController.shared
        hud.decorate = { AnyView($0.environmentObject(model)) }
        // Fan data is only published while some UI shows it; the HUD counts as UI.
        hud.onVisibilityChange = { [weak model] visible in model?.hudVisible = visible }
        hud.openSettings = { id in
            WidgetsSettingsPane.focusedWidget = id
            AppDelegate.show(.widgets)
        }
        hud.start()
        // Writes down what the windows show when HALCYON_UI_DUMP is set (CI's UI snapshot).
        UIDump.scheduleIfRequested()
    }
}
