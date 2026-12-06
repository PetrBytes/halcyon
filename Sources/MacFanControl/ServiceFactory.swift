import FanControlCore
import Foundation

/// Chooses which FanService the app uses.
///
/// Run with `--mock` (or env `MACFANCONTROL_MOCK=1`) to use fake fans and sensors,
/// which is handy for trying the UI on any Mac without installing the helper.
enum ServiceFactory {
    struct Made {
        let service: FanService
        let isMock: Bool
        /// Installs the privileged helper (shows the macOS admin password prompt). nil if not applicable.
        let installHelper: (() throws -> Void)?
    }

    static var mockRequested: Bool {
        CommandLine.arguments.contains("--mock")
            || ProcessInfo.processInfo.environment["MACFANCONTROL_MOCK"] == "1"
    }

    static func make() -> Made {
        if mockRequested {
            return Made(service: MockFanService(), isMock: true, installHelper: nil)
        }
        // The real SMC-backed service is wired in here once it lands in FanControlCore.
        return Made(service: MockFanService(), isMock: true, installHelper: nil)
    }
}
