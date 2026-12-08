import HUDKit
import Integrations
import SwiftUI

/// Wires the widget HUD into the app: registers the built-in widgets and hands the HUD the
/// app's model.
@MainActor
enum HUDSetup {
    /// Registers every widget. Runs from the App's init, before any view lists the widgets:
    /// the registry isn't observable, so a list drawn before registration would stay empty.
    static func registerWidgets() {
        let registry = WidgetRegistry.shared
        guard registry.kinds.isEmpty else { return }
        registry.register(SystemWidget.self)
        registry.register(FansWidget.self)
        registry.register(ProcessesWidget.self)
        for n in 1...StickyNote.count { registry.register(StickyNote.kind(n)) }
        registry.register(IntegrationWidgets.all)   // Claude, Dev Tasks, Downloads, …
        // The paired Windows PC isn't a widget any more: it's a full-screen session
        // (Window › Join PC Session), see Link/Session.
        registry.register(NetworkWidget.self)
        registry.register(PowerWidget.self)
        registry.register(DiskWidget.self)
        registry.register(DisplaysWidget.self)
        registry.register(ClipboardWidget.self)
        registry.register(FocusWidget.self)
        registry.register(MailWidget.self)
        registry.register(CalendarWidget.self)
    }

    /// Called once from AppDelegate at launch.
    static func start(model: AppModel) {
        registerWidgets()
        // The paired PC's Claude usage, added to the Claude widget's while it's on screen.
        ClaudeRemoteBridge.start()
        let hud = HUDController.shared
        hud.decorate = { AnyView(HUDThemed(content: AnyView($0.environmentObject(model)))) }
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

/// Gives the widgets the theme's colours, and follows a change of theme at once.
private struct HUDThemed: View {
    let content: AnyView
    @AppStorage(ThemePreferences.themeKey) private var themeID = AppTheme.defaultID

    var body: some View {
        content.environment(\.hudAppearance, AppTheme.named(themeID).branded ? .halcyon : .plain)
    }
}
