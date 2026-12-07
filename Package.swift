// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Halcyon",
    // macOS 14 for the Observation framework (@Observable): views re-render only when a
    // value they actually read changes, which keeps the live panels cheap.
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FanControlCore", targets: ["FanControlCore"]),
        // Curves, profiles and the control loop logic. Pure Swift, no UI, unit tested.
        .library(name: "FanControlEngine", targets: ["FanControlEngine"]),
        // Demand-driven system monitors (CPU, GPU, memory, processes, disks, network, power).
        // Shared by the menu bar panel, the settings window and the widget overlay.
        .library(name: "SystemMetrics", targets: ["SystemMetrics"]),
        // Widgets for other apps: Claude Code usage, downloads, dev tasks, Spotify, Discord.
        .library(name: "Integrations", targets: ["Integrations"]),
        // The menu bar app (SwiftUI). Bundled into Halcyon.app by scripts/.
        .executable(name: "Halcyon", targets: ["Halcyon"]),
        // Root daemon that performs SMC writes. Also a debug CLI (`halcyon-helper help`).
        .executable(name: "halcyon-helper", targets: ["FanControlHelper"]),
    ],
    targets: [
        .target(name: "FanControlCore"),
        .target(name: "FanControlEngine"),
        .target(name: "SystemMetrics"),
        .target(name: "Integrations", dependencies: ["SystemMetrics"]),
        .executableTarget(name: "Halcyon", dependencies: ["FanControlCore", "FanControlEngine", "SystemMetrics", "Integrations"]),
        .executableTarget(name: "FanControlHelper", dependencies: ["FanControlCore"]),
        .testTarget(name: "FanControlCoreTests", dependencies: ["FanControlCore"]),
        .testTarget(name: "FanControlEngineTests", dependencies: ["FanControlEngine"]),
        .testTarget(name: "SystemMetricsTests", dependencies: ["SystemMetrics"]),
        .testTarget(name: "IntegrationsTests", dependencies: ["Integrations"]),
    ]
)
