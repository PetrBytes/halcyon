import FanControlCore
import HUDKit
import SwiftUI

/// Fan speeds, the active profile and the hottest sensor, from the app's own fan model.
struct FansWidget: HUDWidget {
    static let info = WidgetInfo(
        id: "halcyon.fans", title: "Fans", symbol: "fanblades",
        summary: "Fan speeds, the active profile and the hottest sensor.",
        features: [
            WidgetFeature("profile", "Active profile in the header"),
            WidgetFeature("bars", "Speed bars"),
            WidgetFeature("percent", "Speed as a percentage instead of rpm", on: false),
            WidgetFeature("temps", "CPU and GPU temperature tiles", on: false),
            WidgetFeature("hottest", "Hottest sensor"),
        ],
        width: 250, enabledByDefault: true, defaultPosition: HUDPosition(x: 1, y: 0.3))

    @MainActor static func content(_ context: WidgetContext) -> some View {
        FansWidgetView(context: context)
    }
}

private struct FansWidgetView: View {
    let context: WidgetContext
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HUDCard("Fans", symbol: "fanblades") {
            if model.fans.isEmpty {
                Text("No fans found").foregroundStyle(.secondary)
            }
            ForEach(model.fans) { fan in
                HStack(spacing: 10) {
                    Text(fan.name)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 58, alignment: .leading)
                    if context.isOn("bars") {
                        HUDMeter(fraction(fan), tint: fan.isManual ? Brand.ember : nil)
                    } else {
                        Spacer(minLength: 0)
                    }
                    Text(context.isOn("percent") ? Format.percent(fraction(fan) * 100) : Format.rpm(fan.currentRPM))
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .frame(minWidth: 68, alignment: .trailing)
                }
                .frame(height: 22)
            }
            if context.isOn("temps") {
                HStack(spacing: 6) {
                    HUDStat("CPU", Format.temp(model.sensor(id: SensorCatalog.cpuSensorID)?.celsius))
                    HUDStat("GPU", Format.temp(model.sensor(id: "virtual.gpu.max")?.celsius))
                }
                .padding(.top, 2)
            }
            if context.isOn("hottest"), let hot = hottest {
                HStack {
                    Text("Hottest: \(hot.name)").lineLimit(1)
                    Spacer(minLength: 6)
                    Text(Format.temp(hot.celsius)).monospacedDigit()
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            }
        } accessory: {
            if context.isOn("profile") {
                Text(model.boostActive ? "Boost" : model.activeProfile.name)
            }
        }
    }

    private func fraction(_ fan: Fan) -> Double {
        fan.maxRPM > 0 ? min(max(fan.currentRPM / fan.maxRPM, 0), 1) : 0
    }

    private var hottest: Sensor? {
        model.sensors.filter { !$0.isVirtual && $0.isReliable }.max { $0.celsius < $1.celsius }
    }
}
