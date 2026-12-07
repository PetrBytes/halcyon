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
        // The floating widget HUD and its widget API (no dependencies beyond SwiftUI/AppKit).
        .library(name: "HUDKit", targets: ["HUDKit"]),
        // Widgets for other apps: Claude Code usage, downloads, dev tasks, Spotify, Discord.
        .library(name: "Integrations", targets: ["Integrations"]),
        // Per-app volume on the Mac (Core Audio process taps, macOS 14.2+), output device and master volume.
        .library(name: "HalcyonAudio", targets: ["HalcyonAudio"]),
        // Encrypted LAN link to Halcyon Link on a Windows PC: discovery, pairing, live stats, remote mixer.
        .library(name: "HalcyonLink", targets: ["HalcyonLink"]),
        // The menu bar app (SwiftUI). Bundled into Halcyon.app by scripts/.
        .executable(name: "Halcyon", targets: ["Halcyon"]),
        // Root daemon that performs SMC writes. Also a debug CLI (`halcyon-helper help`).
        .executable(name: "halcyon-helper", targets: ["FanControlHelper"]),
    ],
    targets: [
        .target(name: "FanControlCore"),
        .target(name: "FanControlEngine"),
        // NVMe SMART (drive health) through IOKit's C plug-in interface, which Swift can't call directly.
        .target(name: "CSMART", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        .target(name: "SystemMetrics", dependencies: ["CSMART"], linkerSettings: [.linkedFramework("IOKit")]),
        .target(name: "HUDKit"),
        .target(name: "Integrations", dependencies: ["SystemMetrics", "HUDKit"],
                // The system SQLite, to read Discord's notifications from macOS's notification database.
                linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "HalcyonAudio"),
        .target(name: "HalcyonLink", dependencies: ["SystemMetrics"]),
        .executableTarget(name: "Halcyon", dependencies: ["FanControlCore", "FanControlEngine", "SystemMetrics",
                                                         "HUDKit", "Integrations", "HalcyonAudio", "HalcyonLink"]),
        .executableTarget(name: "FanControlHelper", dependencies: ["FanControlCore"]),
        .testTarget(name: "FanControlCoreTests", dependencies: ["FanControlCore"]),
        .testTarget(name: "FanControlEngineTests", dependencies: ["FanControlEngine"]),
        .testTarget(name: "SystemMetricsTests", dependencies: ["SystemMetrics"]),
        .testTarget(name: "HUDKitTests", dependencies: ["HUDKit"]),
        .testTarget(name: "IntegrationsTests", dependencies: ["Integrations"]),
        .testTarget(name: "HalcyonLinkTests", dependencies: ["HalcyonLink"]),
    ]
)
