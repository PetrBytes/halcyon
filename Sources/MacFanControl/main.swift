// Placeholder entry point so the package builds. The UI thread replaces this
// target with the SwiftUI menu bar app (@main App struct).
import FanControlCore

let service = MockFanService()
for s in try service.listSensors() { print(s.name, s.celsius) }
