import AppKit
import HalcyonLink
import SwiftUI

/// Settings › PC Link: the way in to the paired Windows PC's window and the Mac's own mixer,
/// and the list of paired PCs.
struct PCLinkPane: View {
    @State private var forgetting: PairedPC?
    private var link: LinkSession { .shared }

    var body: some View {
        SettingsPage(title: "PC Link",
                     subtitle: "Watch and control a Windows PC from your Mac: its temperatures, usage, processes and sound.") {
            if link.pcs.isEmpty {
                HeroState(art: .symbol("pc"), title: "Bring your PC along",
                          message: "Pair a Windows PC running Halcyon Link to see its temperatures, usage and apps here and turn its volume up or down. End-to-end encrypted, and it never leaves your network.") {
                    Button("Pair a PC…") { WindowRouter.open(RemotePCWindow.sceneID) }
                        .buttonStyle(.prominentPremium)
                    Button("How It Works") {
                        if let url = URL(string: "https://github.com/PetrBytes/halcyon/blob/main/docs/PC_LINK.md") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            SettingsCard(title: "Windows PC",
                         footer: "Install Halcyon Link on the PC, then pair it from the Remote PC window with the code it shows. Everything between the two is end-to-end encrypted and stays on your network. Halcyon only connects while a session or the Remote PC window is open.") {
                SettingsRow(symbol: "play.rectangle.fill", title: "PC session",
                            subtitle: "The PC's live figures, mixer and Claude usage, full screen. Esc leaves.") {
                    Button("Join Session") { PCSessionController.shared.join() }
                        .buttonStyle(.prominentPremium)
                }
                SettingsDivider()
                SettingsRow(symbol: "pc", title: "Remote PC", subtitle: status) {
                    Button(link.pcs.isEmpty ? "Pair a PC…" : "Open Remote PC") {
                        WindowRouter.open(RemotePCWindow.sceneID)
                    }
                }
                ForEach(link.pcs) { pc in
                    SettingsDivider()
                    let active = pc == link.activePC
                    SettingsRow(symbol: active ? "checkmark.circle.fill" : "desktopcomputer", title: pc.name,
                                subtitle: "Paired " + pc.pairedAt.formatted(date: .abbreviated, time: .omitted),
                                tint: active ? .accentColor : .secondary) {
                        HStack(spacing: 6) {
                            if !active { Button("Use") { link.select(pc) } }
                            Button("Forget…", role: .destructive) { forgetting = pc }
                        }
                        .controlSize(.small)
                    }
                }
            }

            SettingsCard(title: "This Mac's sound") {
                SettingsRow(symbol: "slider.vertical.3", title: "Mac Sound Mixer",
                            subtitle: "A volume for each app, the output device and the master volume.") {
                    Button("Open Mixer") { WindowRouter.open(MixerWindow.sceneID) }
                }
            }

            SettingsCard(title: "Keyboard shortcuts") {
                shortcut("⌥⌘J", "Join the PC session")
                SettingsDivider()
                shortcut("⌥⌘P", "Remote PC window")
                SettingsDivider()
                shortcut("⌥⌘M", "Mac Sound Mixer")
            }
        }
        // Loads the list of paired PCs. An empty subscription never opens a connection.
        .task { await link.demand(Subscription()) }
        .confirmationDialog("Forget \(forgetting?.name ?? "this PC")?",
                            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                            presenting: forgetting) { pc in
            Button("Forget", role: .destructive) { link.forget(pc) }
        } message: { _ in
            Text("It won't be able to connect again until you pair it again.")
        }
    }

    private var status: String {
        switch link.phase {
        case .connected: return "Connected to \(link.activePC?.name ?? "your PC"), end-to-end encrypted."
        case let .connecting(name): return "Connecting to \(name)…"
        case let .failed(message): return message
        case .notPaired: return "No PC paired yet."
        case .idle:
            if let pc = link.activePC { return "Paired with \(pc.name)." }
            return "No PC paired yet."
        }
    }

    private func shortcut(_ keys: String, _ action: String) -> some View {
        SettingsRow(symbol: "keyboard", title: action, tint: .secondary) {
            Text(keys)
                .font(.callout.monospaced().weight(.medium))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.hoverFill))
        }
    }
}
