import HalcyonLink
import Network
import HUDKit
import SwiftUI

/// Setup for the PC link: find Halcyon Link PCs on the network, pair by typing this Mac's
/// one-time code into the PC, and manage (revoke) paired PCs.
struct PairingView: View {
    var onDone: () -> Void = {}
    @State private var manualHost = ""
    @State private var confirmForget: PairedPC?
    private var link: LinkSession { .shared }
    private var discovery: LinkDiscovery { .shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                PageHeader(title: "Connect Your PC",
                           subtitle: "See your Windows PC's stats and control its volume from this Mac.")
                switch link.pairing {
                case .none: finder
                case let .connecting(name): progress("Contacting \(name)…")
                case let .showCode(code, pcName): codeCard(code: code, pcName: pcName)
                case let .done(name): success(name)
                case let .failed(message): failure(message)
                }
                if !link.pcs.isEmpty { pairedList }
                securityNote
            }
            .padding(Theme.pagePadding)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task { await discovery.demand() }
        .alert("Forget \(confirmForget?.name ?? "this PC")?", isPresented: Binding(
            get: { confirmForget != nil }, set: { if !$0 { confirmForget = nil } })) {
            Button("Forget", role: .destructive) {
                if let pc = confirmForget { link.forget(pc) }
                confirmForget = nil
            }
            Button("Cancel", role: .cancel) { confirmForget = nil }
        } message: {
            Text("It won't be able to connect to this Mac until you pair again. Also remove this Mac in Halcyon Link on the PC.")
        }
    }

    // MARK: Steps

    private var finder: some View {
        VStack(alignment: .leading, spacing: 12) {
            steps
            HStack {
                Text("PCs on this network").font(.headline)
                Spacer()
                if discovery.isBrowsing { ProgressView().controlSize(.small) }
            }
            if discovery.found.isEmpty {
                Text(discovery.problem ?? "Looking for Halcyon Link… Make sure it's running on the PC and both are on the same network.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }
            ForEach(discovery.found) { pc in
                HStack(spacing: 10) {
                    SymbolTile(symbol: "pc")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(pc.name).font(.callout.weight(.medium))
                        if let fp = pc.fingerprint {
                            Text("ID \(fp)").font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let fp = pc.fingerprint, link.pcs.contains(where: { $0.fingerprint == fp }) {
                        Tag(text: "Paired", tint: Palette.good)
                    } else {
                        Button("Pair") { link.pair(endpoint: pc.endpoint, displayName: pc.name) }
                            .buttonStyle(.prominentPremium)
                    }
                }
                .padding(.vertical, 4)
                .hoverHighlight()
            }
            DisclosureGroup("Enter an address instead") {
                HStack {
                    TextField("192.168.1.20 or 192.168.1.20:\(LinkConstants.defaultPort)", text: $manualHost)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(pairManually)
                    Button("Pair", action: pairManually).disabled(endpoint(from: manualHost) == nil)
                }
                .padding(.top, 6)
            }
            .font(.callout)
        }
        .card()
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 6) {
            step(1, "Install and open Halcyon Link on your PC.")
            step(2, "Click its tray icon and choose “Pair a Mac”.")
            step(3, "Click Pair next to your PC below, then type the code this Mac shows into the PC.")
        }
        .padding(.bottom, 4)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)").font(.caption.weight(.bold)).foregroundStyle(.white)
                .frame(width: 18, height: 18).background(Circle().fill(Color.accentColor))
            Text(text).font(.callout)
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text)
            Spacer()
            Button("Cancel") { link.cancelPairing() }
        }
        .card()
    }

    private func codeCard(code: String, pcName: String) -> some View {
        VStack(spacing: 14) {
            Text("Type this code into Halcyon Link on \(pcName)").font(.headline)
            HStack(spacing: 12) {
                ForEach(Array(Self.groups(of: code).enumerated()), id: \.offset) { _, group in
                    Text(group)
                        .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                        .tracking(3)
                        .padding(.horizontal, 14)
                        .frame(height: 56)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.hoverFill))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Pairing code \(Self.groups(of: code).joined(separator: " "))")
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for the code to be typed on the PC…").foregroundStyle(.secondary)
            }
            Text("Both computers check the code, so nothing else on your network can slip in between. It works once and expires after two minutes.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Cancel") { link.cancelPairing() }
        }
        .frame(maxWidth: .infinity)
        .card(padding: 22)
    }

    /// "901965357716" → ["9019", "6535", "7716"]
    static func groups(of code: String) -> [String] {
        var groups: [String] = []
        var rest = Substring(code)
        while !rest.isEmpty {
            groups.append(String(rest.prefix(4)))
            rest = rest.dropFirst(4)
        }
        return groups
    }

    private func success(_ name: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill").font(.title).foregroundStyle(Palette.good)
            VStack(alignment: .leading, spacing: 2) {
                Text("Paired with \(name)").font(.headline)
                Text("The connection is end-to-end encrypted.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Show Dashboard") {
                link.dismissPairingResult()
                onDone()
            }
            .buttonStyle(.prominentPremium)
        }
        .card()
    }

    private func failure(_ message: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").font(.title2).foregroundStyle(Palette.warning)
            Text(message).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Try Again") { link.dismissPairingResult() }
        }
        .card()
    }

    private var pairedList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Paired PCs").font(.headline)
            ForEach(link.pcs) { pc in
                HStack(spacing: 10) {
                    SymbolTile(symbol: "pc", tint: pc == link.activePC ? .accentColor : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(pc.name).font(.callout.weight(.medium))
                        Text("ID \(pc.fingerprint) · paired \(pc.pairedAt.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if pc != link.activePC {
                        Button("Use") { link.select(pc); onDone() }
                    } else if link.pairing == .none {
                        Button("Show Dashboard") { onDone() }
                    }
                    Button("Forget…", role: .destructive) { confirmForget = pc }
                }
                .padding(.vertical, 3)
            }
        }
        .card()
    }

    private var securityNote: some View {
        Label {
            Text("End-to-end encrypted (P-256 key exchange, AES-256-GCM). Pairing needs a one-time code typed at the PC, so nobody else on the network can pair, read or change anything. Halcyon Link can only report stats and change volumes: it can't run programs or read files.")
                .font(.caption).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: "lock.shield").foregroundStyle(Palette.good)
        }
    }

    // MARK: Manual address

    private func pairManually() {
        guard let endpoint = endpoint(from: manualHost) else { return }
        link.pair(endpoint: endpoint, displayName: manualHost)
    }

    private func endpoint(from text: String) -> NWEndpoint? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        var host = trimmed
        var port = LinkConstants.defaultPort
        if let colon = trimmed.lastIndex(of: ":"), !trimmed.contains("]"), trimmed.filter({ $0 == ":" }).count == 1 {
            host = String(trimmed[..<colon])
            guard let p = UInt16(trimmed[trimmed.index(after: colon)...]) else { return nil }
            port = p
        }
        guard !host.isEmpty, let p = NWEndpoint.Port(rawValue: port) else { return nil }
        return .hostPort(host: NWEndpoint.Host(host), port: p)
    }
}
