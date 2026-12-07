import HUDKit
import SwiftUI

/// Up to three sticky notes. Lines written as "- [ ] task" / "- [x] task" become checkboxes,
/// which can be ticked in the app window (the HUD itself is click-through).
enum StickyNote {
    static let count = 3

    struct NoteColor: Identifiable {
        let id: String
        let name: String
        let color: Color
    }

    static let colors = [
        NoteColor(id: "yellow", name: "Yellow", color: .yellow), NoteColor(id: "orange", name: "Orange", color: .orange),
        NoteColor(id: "pink", name: "Pink", color: .pink), NoteColor(id: "purple", name: "Purple", color: .purple),
        NoteColor(id: "blue", name: "Blue", color: .blue), NoteColor(id: "green", name: "Green", color: .green),
        NoteColor(id: "graphite", name: "Graphite", color: .gray),
    ]

    static let starterText = """
        - [ ] Press ⌥` to show or hide the widgets
        - [ ] Arrange them in Halcyon › Widgets
        Edit this note there too.
        """

    static func kind(_ n: Int) -> WidgetKind {
        let info = WidgetInfo(
            id: "halcyon.note.\(n)", title: n == 1 ? "Sticky Note" : "Sticky Note \(n)", symbol: "note.text",
            summary: "A note on your screen, with optional checkboxes.",
            features: [
                WidgetFeature("title", "Show the title"),
                WidgetFeature("checklist", "Turn “- [ ]” lines into checkboxes"),
                WidgetFeature("large", "Larger text", on: false),
            ],
            width: 230, enabledByDefault: n == 1,
            defaultPosition: HUDPosition(x: 0, y: n == 1 ? 0 : 0.3 * Double(n - 1)))
        return WidgetKind(info: info,
                          content: { AnyView(StickyNoteView(context: $0)) },
                          settings: { AnyView(StickyNoteSettings(context: $0)) })
    }

    static func color(_ id: String?) -> Color {
        colors.first { $0.id == id }?.color ?? .yellow
    }

    /// A line of the note: plain text, or a checkbox item.
    enum Line {
        case text(String)
        case item(done: Bool, text: String)

        init(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            for (prefix, done) in [("- [ ] ", false), ("- [x] ", true), ("- [X] ", true)] where trimmed.hasPrefix(prefix) {
                self = .item(done: done, text: String(trimmed.dropFirst(prefix.count)))
                return
            }
            self = .text(raw)
        }
    }
}

private struct StickyNoteView: View {
    let context: WidgetContext

    var body: some View {
        let text = context.option("text") ?? (context.info.id.hasSuffix(".1") ? StickyNote.starterText : "")
        let showTitle = context.isOn("title")
        let lines = text.components(separatedBy: "\n")
        HUDCard(showTitle ? (context.option("title") ?? "Note") : nil,
                symbol: showTitle ? "note.text" : nil,
                tint: StickyNote.color(context.option("color"))) {
            VStack(alignment: .leading, spacing: 4) {
                if text.isEmpty {
                    Text("Empty note").foregroundStyle(.tertiary)
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { index, raw in
                    line(StickyNote.Line(raw), index: index, lines: lines)
                }
            }
            .font(.system(size: context.isOn("large") ? 15 : 13))
        }
    }

    @ViewBuilder
    private func line(_ line: StickyNote.Line, index: Int, lines: [String]) -> some View {
        switch line {
        case .item(let done, let text) where context.isOn("checklist"):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: done ? "checkmark.square.fill" : "square")
                    .foregroundStyle(done ? Color.primary : Color.secondary)
                    .onTapGesture {
                        guard context.isInteractive else { return }
                        var copy = lines
                        copy[index] = (done ? "- [ ] " : "- [x] ") + text
                        context.setOption("text", copy.joined(separator: "\n"))
                    }
                Text(text)
                    .strikethrough(done)
                    .foregroundStyle(done ? Color.secondary : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .item(let done, let text):
            Text((done ? "- [x] " : "- [ ] ") + text).fixedSize(horizontal: false, vertical: true)
        case .text(let text):
            Text(text.isEmpty ? " " : text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct StickyNoteSettings: View {
    let context: WidgetContext

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Title", text: context.binding("title", default: "Note"))
                .textFieldStyle(.roundedBorder)
            TextEditor(text: context.binding("text", default: context.info.id.hasSuffix(".1") ? StickyNote.starterText : ""))
                .font(.system(size: 13))
                .frame(height: 110)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            HStack(spacing: 8) {
                Text("Colour").foregroundStyle(.secondary)
                ForEach(StickyNote.colors) { entry in
                    let selected = (context.option("color") ?? "yellow") == entry.id
                    Circle()
                        .fill(entry.color.gradient)
                        .frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.9 : 0), lineWidth: 2))
                        .help(entry.name)
                        .onTapGesture { context.setOption("color", entry.id) }
                }
            }
        }
    }
}
