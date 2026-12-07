import Foundation
import Observation

/// Cloudflare WARP, switched on and off through its own command-line tool (`warp-cli`), which
/// the WARP app installs. Nothing runs until the quick menu opens: then Halcyon asks WARP once
/// whether it is connected.
@MainActor @Observable
final class WarpVPN {
    static let shared = WarpVPN()

    /// WARP is installed (its `warp-cli` was found).
    private(set) var isInstalled = false
    private(set) var isConnected = false
    /// Connecting or disconnecting right now.
    private(set) var isBusy = false
    /// Why the last switch didn't work, in WARP's words.
    private(set) var problem: String?

    @ObservationIgnored private var cli: String?

    private static let candidates = ["/usr/local/bin/warp-cli", "/opt/homebrew/bin/warp-cli",
                                     "/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli"]

    /// Looks for WARP and reads whether it is connected.
    func refresh() async {
        cli = ProcessRunner.find("warp-cli", in: Self.candidates)
        isInstalled = cli != nil
        guard let cli else {
            isConnected = false
            return
        }
        let status = await ProcessRunner.run(cli, ["status"], timeout: 5)
        isConnected = Self.isConnected(status.output)
    }

    func toggle() async {
        guard let cli, !isBusy else { return }
        isBusy = true
        problem = nil
        let result = await ProcessRunner.run(cli, [isConnected ? "disconnect" : "connect"], timeout: 15)
        if !result.succeeded { problem = result.message.isEmpty ? "WARP didn't answer." : result.message }
        // The tunnel takes a moment to come up or go down.
        try? await Task.sleep(for: .seconds(1.2))
        await refresh()
        isBusy = false
    }

    /// `warp-cli status` prints "Status update: Connected" (or Disconnected, Connecting…).
    nonisolated static func isConnected(_ status: String) -> Bool {
        let text = status.lowercased()
        return text.contains("connected") && !text.contains("disconnected") && !text.contains("connecting")
    }
}
