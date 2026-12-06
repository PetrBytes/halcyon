// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacFanControl",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "FanControlCore", targets: ["FanControlCore"]),
        // Curves, profiles and the control loop logic. Pure Swift, no UI, unit tested.
        .library(name: "FanControlEngine", targets: ["FanControlEngine"]),
        // The menu bar app (SwiftUI). Bundled into MacFanControl.app by scripts/.
        .executable(name: "MacFanControl", targets: ["MacFanControl"]),
        // Root daemon that performs SMC writes. Also a debug CLI (`macfancontrol-helper help`).
        .executable(name: "macfancontrol-helper", targets: ["FanControlHelper"]),
    ],
    targets: [
        .target(name: "FanControlCore"),
        .target(name: "FanControlEngine"),
        .executableTarget(name: "MacFanControl", dependencies: ["FanControlCore", "FanControlEngine"]),
        .executableTarget(name: "FanControlHelper", dependencies: ["FanControlCore"]),
        .testTarget(name: "FanControlCoreTests", dependencies: ["FanControlCore"]),
        .testTarget(name: "FanControlEngineTests", dependencies: ["FanControlEngine"]),
    ]
)
