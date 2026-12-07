import AppKit

/// Writes down what the app's windows show, so the UI can be checked where nobody can look at
/// the screen: scripts/ui-snapshot.sh runs the app this way on CI. It does nothing unless the
/// environment variable HALCYON_UI_DUMP names a folder. Then, a few seconds after launch, it
/// saves there:
///  - views.txt: every window with its view tree (frames, hidden views, button titles, and the
///    size limits SwiftUI puts on its hosting views),
///  - accessibility.txt: the accessibility tree, which lists SwiftUI's text and controls with
///    their frames on screen,
///  - window-N.png: each visible window drawn by the app itself (no Screen Recording permission
///    needed, though some layers can come out empty).
@MainActor
enum UIDump {
    static func scheduleIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["HALCYON_UI_DUMP"], !path.isEmpty else { return }
        let delay = environment["HALCYON_UI_DUMP_DELAY"].flatMap(Double.init) ?? 5
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            write(to: URL(fileURLWithPath: path, isDirectory: true))
        }
    }

    static func write(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var views = "screens: " + NSScreen.screens
            .map { rect($0.frame) + " visible " + rect($0.visibleFrame) }
            .joined(separator: ", ") + "\n"
        let pointer = NSEvent.mouseLocation
        views += String(format: "pointer: (%.0f, %.0f)\n", pointer.x, pointer.y)
        var accessibility = ""
        for (index, window) in NSApp.windows.enumerated() {
            let header = "\nwindow \(index): \(name(window)) title=\(quote(window.title))"
                + " id=\(window.identifier?.rawValue ?? "-") frame=\(rect(window.frame))"
                + " content=\(rect(window.contentLayoutRect)) visible=\(window.isVisible)"
                + " key=\(window.isKeyWindow) level=\(window.level.rawValue)"
                + String(format: " alpha=%.2f\n", window.alphaValue)
            views += header
            accessibility += header
            for item in window.toolbar?.items ?? [] {
                views += "  toolbar item \(item.itemIdentifier.rawValue) label=\(quote(item.label))\n"
            }
            guard let root = window.contentView?.superview ?? window.contentView else { continue }
            var budget = 3000
            describe(root, depth: 1, budget: &budget, into: &views)
            budget = 3000
            describeAccessibility(window, depth: 1, budget: &budget, into: &accessibility)
            if window.isVisible {
                saveImage(of: root, to: folder.appendingPathComponent("window-\(index).png"))
            }
        }
        try? views.write(to: folder.appendingPathComponent("views.txt"), atomically: true, encoding: .utf8)
        try? accessibility.write(to: folder.appendingPathComponent("accessibility.txt"),
                                 atomically: true, encoding: .utf8)
    }

    private static func describe(_ view: NSView, depth: Int, budget: inout Int, into out: inout String) {
        guard budget > 0, depth < 60 else { return }
        budget -= 1
        var line = String(repeating: "  ", count: depth) + name(view) + " " + rect(view.frame)
        if view.isHidden { line += " hidden" }
        if view.alphaValue < 1 { line += String(format: " alpha=%.2f", view.alphaValue) }
        if let button = view as? NSButton {
            if !button.title.isEmpty { line += " title=" + quote(button.title) }
        } else if let control = view as? NSControl, !control.stringValue.isEmpty {
            line += " value=" + quote(control.stringValue)
        }
        // Size limits on the view itself, such as the minimum size SwiftUI asks for its content.
        let limits = view.constraints.compactMap { c -> String? in
            guard c.firstItem === view, c.secondItem == nil,
                  c.firstAttribute == .width || c.firstAttribute == .height else { return nil }
            let relation = c.relation == .greaterThanOrEqual ? ">=" : c.relation == .lessThanOrEqual ? "<=" : "="
            return (c.firstAttribute == .width ? "w" : "h") + relation + String(format: "%.0f", c.constant)
        }
        if !limits.isEmpty { line += " [" + limits.joined(separator: " ") + "]" }
        out += line + "\n"
        for subview in view.subviews {
            describe(subview, depth: depth + 1, budget: &budget, into: &out)
        }
    }

    private static func describeAccessibility(_ element: NSObject, depth: Int, budget: inout Int,
                                              into out: inout String) {
        guard budget > 0, depth < 60 else { return }
        budget -= 1
        var line = String(repeating: "  ", count: depth)
            + ((attribute(element, "accessibilityRole") as? String) ?? name(element))
        for key in ["accessibilityTitle", "accessibilityLabel", "accessibilityValue"] {
            guard let value = attribute(element, key), !(value is NSNull) else { continue }
            let text = "\(value)"
            if !text.isEmpty { line += " " + quote(text) }
        }
        if let frame = attribute(element, "accessibilityFrame") as? NSValue {
            line += " " + rect(frame.rectValue)
        }
        out += line + "\n"
        for child in attribute(element, "accessibilityChildren") as? [Any] ?? [] {
            if let child = child as? NSObject {
                describeAccessibility(child, depth: depth + 1, budget: &budget, into: &out)
            }
        }
    }

    /// An accessibility property read by name, so it works for every element class (SwiftUI's
    /// are private).
    private static func attribute(_ element: NSObject, _ key: String) -> Any? {
        element.responds(to: NSSelectorFromString(key)) ? element.value(forKey: key) : nil
    }

    private static func saveImage(of view: NSView, to url: URL) {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func rect(_ r: CGRect) -> String {
        String(format: "(%.0f, %.0f, %.0f x %.0f)", r.minX, r.minY, r.width, r.height)
    }

    private static func quote(_ text: String) -> String {
        "\"" + text.prefix(100).replacingOccurrences(of: "\n", with: " ") + "\""
    }

    private static func name(_ object: AnyObject) -> String {
        String(String(describing: type(of: object)).prefix(while: { $0 != "<" }).prefix(80))
    }
}
