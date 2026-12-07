import Foundation
import Network
import Observation

/// Finds Halcyon Link PCs on the local network with Bonjour (`_halcyonlink._tcp`).
/// Runs only while something needs it.
@MainActor @Observable
public final class LinkDiscovery {
    public static let shared = LinkDiscovery()
    public static let serviceType = "_halcyonlink._tcp"

    public struct Found: Identifiable, Hashable {
        public let name: String
        /// Fingerprint of the PC's identity key from the TXT record, if advertised.
        public let fingerprint: String?
        public let endpoint: NWEndpoint
        public var id: String { name }
    }

    public private(set) var found: [Found] = []
    public private(set) var isBrowsing = false
    public private(set) var problem: String?

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var users = 0

    /// Browses while the calling task runs (SwiftUI `.task { }`).
    public func demand() async {
        retain()
        defer { release() }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
    }

    func retain() {
        users += 1
        if users == 1 { start() }
    }

    func release() {
        users = max(0, users - 1)
        if users == 0 { stop() }
    }

    /// Waits up to `timeout` for a PC with this fingerprint to show up.
    func endpoint(for fingerprint: String, timeout: TimeInterval) async -> NWEndpoint? {
        retain()
        defer { release() }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let hit = found.first(where: { $0.fingerprint == fingerprint }) { return hit.endpoint }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return found.first(where: { $0.fingerprint == fingerprint })?.endpoint
    }

    private func start() {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: parameters)
        b.browseResultsChangedHandler = { results, _ in
            let list = results.compactMap { result -> Found? in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                var fingerprint: String?
                if case let .bonjour(txt) = result.metadata { fingerprint = txt["id"]?.lowercased() }
                return Found(name: name, fingerprint: fingerprint, endpoint: result.endpoint)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { LinkDiscovery.shared.update(list) }
            }
        }
        b.stateUpdateHandler = { state in
            var message: String?
            if case let .failed(error) = state { message = "Network search failed: \(error.localizedDescription)" }
            if case let .waiting(error) = state { message = "Waiting for the network: \(error.localizedDescription)" }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { LinkDiscovery.shared.problem = message }
            }
        }
        b.start(queue: .main)
        browser = b
        isBrowsing = true
    }

    private func stop() {
        browser?.cancel()
        browser = nil
        isBrowsing = false
        found = []
    }

    private func update(_ list: [Found]) {
        if list != found { found = list }
    }
}
