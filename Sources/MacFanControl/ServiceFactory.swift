import FanControlCore
import Foundation

/// Chooses which FanService the app uses.
///
/// Normally that's the real `SMCFanService`. Run with `--mock` (or env `MACFANCONTROL_MOCK=1`)
/// to use fake fans and sensors instead, which is handy for trying the UI on any Mac without
/// installing the helper. If the SMC can't be opened at all, the app also falls back to the mock
/// and says so.
enum ServiceFactory {
    struct Made {
        let service: FanService
        let isMock: Bool
        /// Installs or updates the privileged helper (shows the macOS admin password prompt). Blocks.
        let installHelper: (() throws -> Void)?
        /// Removes the helper. Blocks.
        let uninstallHelper: (() throws -> Void)?
        /// Shown to the user if something went wrong while choosing.
        let startupMessage: String?
    }

    static var mockRequested: Bool {
        CommandLine.arguments.contains("--mock")
            || ProcessInfo.processInfo.environment["MACFANCONTROL_MOCK"] == "1"
    }

    static func make() -> Made {
        if mockRequested {
            return Made(service: MockFanService(), isMock: true, installHelper: nil,
                        uninstallHelper: nil, startupMessage: nil)
        }
        do {
            let service = try SMCFanService()
            return Made(service: service, isMock: false,
                        installHelper: { try HelperInstaller.install() },
                        uninstallHelper: { try HelperInstaller.uninstall() },
                        startupMessage: nil)
        } catch {
            return Made(service: MockFanService(), isMock: true, installHelper: nil, uninstallHelper: nil,
                        startupMessage: "Couldn't open this Mac's SMC (\(error.localizedDescription)). Showing demo data instead.")
        }
    }
}
