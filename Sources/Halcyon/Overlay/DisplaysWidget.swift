import AppKit
import HUDKit
import SwiftUI
import SystemMetrics

/// Display brightness and the keyboard light. Levels in the HUD; sliders in the app window,
/// where the widget can be clicked.
struct DisplaysWidget: HUDWidget {
    static let info = WidgetInfo(
        id: "halcyon.displays", title: "Displays", symbol: "display",
        summary: "Brightness of each display and the keyboard light.",
        features: [
            WidgetFeature("displays", "Display brightness"),
            WidgetFeature("keyboard", "Keyboard light"),
        ],
        width: 260, defaultPosition: HUDPosition(x: 0, y: 1))

    @MainActor static func content(_ context: WidgetContext) -> some View {
        DisplaysWidgetView(context: context)
    }
}

private struct DisplaysWidgetView: View {
    let context: WidgetContext
    private var monitor: DisplayMonitor { .shared }

    var body: some View {
        HUDCard("Displays", symbol: "display") {
            if !monitor.hasRead {
                Text("Reading…").foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    if context.isOn("displays") {
                        ForEach(monitor.displays) { display in
                            LevelRow(title: Self.name(of: display), symbol: display.isBuiltIn ? "laptopcomputer" : "display",
                                     level: display.level, interactive: context.isInteractive,
                                     unavailable: "Brightness is set on the display itself") {
                                monitor.setBrightness($0, display: display.id)
                            }
                        }
                    }
                    if context.isOn("keyboard"), let keyboard = monitor.keyboard {
                        LevelRow(title: "Keyboard light", symbol: "light.max", level: keyboard,
                                 interactive: context.isInteractive, unavailable: "") {
                            monitor.setKeyboard($0)
                        }
                    }
                    if monitor.displays.isEmpty, monitor.keyboard == nil {
                        Text("No display Halcyon can dim.").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task { await DisplayMonitor.shared.demand() }
    }

    /// The name macOS shows in Displays settings, e.g. "Built-in Retina Display".
    @MainActor static func name(of display: DisplayLevel) -> String {
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.id
        }
        return screen?.localizedName ?? (display.isBuiltIn ? "Built-in display" : "Display")
    }
}

/// A title, a percentage and either a meter (HUD) or a slider (app window).
private struct LevelRow: View {
    let title: String
    let symbol: String
    let level: Double?
    let interactive: Bool
    let unavailable: String
    let set: (Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 16)
                Text(title).lineLimit(1)
                Spacer(minLength: 6)
                Text(level.map { Format.load($0) } ?? "–").fontWeight(.semibold).monospacedDigit()
            }
            if let level {
                if interactive {
                    Slider(value: Binding(get: { level }, set: set), in: 0...1)
                        .controlSize(.small)
                        .accessibilityLabel(title)
                } else {
                    HUDMeter(level)
                }
            } else if !unavailable.isEmpty {
                Text(unavailable).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}
