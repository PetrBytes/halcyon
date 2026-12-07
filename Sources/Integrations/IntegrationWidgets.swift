import HUDKit

// Integrations: widgets for other apps (Claude Code usage, downloads, dev tasks, Spotify,
// Discord). Each widget lives in its own folder with an @Observable monitor that samples
// through SystemMetrics' Monitor / SampleSchedule. Widget views start their monitor with
// `.task { await X.shared.demand() }`, and the HUD only builds views while it is on screen,
// so a hidden widget costs nothing.
//
// Folders: Claude/, DevTasks/, Downloads/, Spotify/, Discord/, plus Support/ for shared helpers.

/// Every integration widget. The app registers them at launch with
/// `WidgetRegistry.shared.register(IntegrationWidgets.all)`.
public enum IntegrationWidgets {
    public static let all: [any HUDWidget.Type] = [
        ClaudeWidget.self,
        DevTasksWidget.self,
        DownloadsWidget.self,
        SpotifyWidget.self,
        DiscordWidget.self,
    ]
}
