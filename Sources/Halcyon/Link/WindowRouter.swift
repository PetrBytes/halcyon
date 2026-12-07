import AppKit
import SwiftUI

/// Opens the app's SwiftUI windows from anywhere (menus, the HUD, AppKit code).
@MainActor
enum WindowRouter {
    static var openWindow: OpenWindowAction?

    static func open(_ id: String) {
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains(id) == true && $0.isVisible }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow?.callAsFunction(id: id)
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Window menu items for the PC window and the mixer. Also hands `WindowRouter` the
/// openWindow action, which SwiftUI only gives to scenes and views.
struct LinkCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        let _ = { WindowRouter.openWindow = openWindow }()
        CommandGroup(before: .windowList) {
            Button("Join PC Session") { PCSessionController.shared.join() }
                .keyboardShortcut("j", modifiers: [.command, .option])
            Button("Remote PC") { WindowRouter.open(RemotePCWindow.sceneID) }
                .keyboardShortcut("p", modifiers: [.command, .option])
            Button("Mac Sound Mixer") { WindowRouter.open(MixerWindow.sceneID) }
                .keyboardShortcut("m", modifiers: [.command, .option])
            Divider()
        }
    }
}
