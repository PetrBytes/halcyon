import AppKit
import HUDKit
import ObjectiveC
import SwiftUI

/// The app's small design system: one place for spacing, corner radii, card surfaces,
/// hover/press feedback and the custom controls built on them.
///
/// Inspired by macOS (materials, SF Symbols), Windows 11 (soft hover fills, pill
/// selection) and Claude's UI (calm surfaces, generous spacing, thin borders).
/// Every effect is a cheap fill/stroke change with a short animation, so nothing here
/// costs CPU while the app sits still.
enum Theme {
    static let radius: CGFloat = 12
    static let smallRadius: CGFloat = 8
    static let spacing: CGFloat = 16
    static let pagePadding: CGFloat = 22
    static let hoverAnimation = Animation.easeOut(duration: 0.14)

    /// Card surface: white in light mode, a slightly lighter layer than the window in dark mode.
    static let cardFill = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.055) : NSColor(white: 1, alpha: 0.85)
    })
    static let cardHoverFill = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.075) : NSColor(white: 1, alpha: 1)
    })
    /// Raised element on top of a track (selected pill): brighter than its surroundings.
    static let raisedFill = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.14) : NSColor(white: 1, alpha: 1)
    })
    static let border = Color.primary.opacity(0.08)
    static let hoverFill = Color.primary.opacity(0.06)
    static let pressFill = Color.primary.opacity(0.11)
}

// MARK: - Surfaces

struct CardModifier: ViewModifier {
    var padding: CGFloat = 16
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .padding(padding)
            // No drop shadow on purpose: blurred shadows are re-rasterized on the CPU every
            // time live numbers change. A fill and a fine edge give the same lift for free.
            .background(CardSurface(hovering: hovering))
            .onHover { h in withAnimation(Theme.hoverAnimation) { hovering = h } }
    }
}

/// The fill and edge of every card, tile and module in the app. Under a theme with its own
/// canvas (Halcyon, Midnight) it is a faint sheet of glass with a lit top edge; otherwise the
/// plain card fill. The edge is one device pixel wide, so it stays crisp on a Retina display.
struct CardSurface: View {
    var cornerRadius: CGFloat = Theme.radius
    var hovering = false
    @Environment(\.appTheme) private var theme
    @Environment(\.displayScale) private var scale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let hairline = 1 / max(scale, 1)
        if theme.canvas != nil {
            shape
                .fill(LinearGradient(colors: [Color.white.opacity(hovering ? 0.10 : 0.075),
                                              Color.white.opacity(hovering ? 0.055 : 0.035)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(shape.strokeBorder(
                    hovering ? AnyShapeStyle(Color.accentColor.opacity(0.5))
                             : AnyShapeStyle(LinearGradient(colors: [Color.white.opacity(0.17), Color.white.opacity(0.045)],
                                                            startPoint: .top, endPoint: .bottom)),
                    lineWidth: hairline))
        } else {
            shape
                .fill(hovering ? Theme.cardHoverFill : Theme.cardFill)
                .overlay(shape.strokeBorder(hovering ? Color.accentColor.opacity(0.25) : Theme.border.opacity(1.6),
                                            lineWidth: hairline))
        }
    }
}

extension View {
    /// A rounded, softly shadowed surface that brightens its border on hover.
    func card(padding: CGFloat = 16) -> some View { modifier(CardModifier(padding: padding)) }

    /// A rounded fill that appears under the pointer (list rows, menu items).
    func hoverHighlight(cornerRadius: CGFloat = Theme.smallRadius, inset: CGFloat = -6) -> some View {
        modifier(HoverHighlight(cornerRadius: cornerRadius, inset: inset))
    }
}

struct HoverHighlight: ViewModifier {
    let cornerRadius: CGFloat
    let inset: CGFloat
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(hovering ? Theme.hoverFill : .clear)
                    .padding(inset)
            )
            .contentShape(Rectangle())
            .onHover { h in withAnimation(Theme.hoverAnimation) { hovering = h } }
    }
}

// MARK: - Buttons

/// Default look for every Button in the app: a soft rounded fill that appears on hover,
/// deepens when pressed and dims when disabled. `.prominent` is the accent-coloured
/// call to action; `.destructive` tints red.
struct PremiumButtonStyle: ButtonStyle {
    enum Kind { case standard, prominent, destructive, plain }
    var kind: Kind = .standard

    func makeBody(configuration: Configuration) -> some View {
        PremiumButton(configuration: configuration, kind: kind)
    }

    private struct PremiumButton: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlSize) private var controlSize
        @Environment(\.appTheme) private var theme
        @State private var hovering = false

        var body: some View {
            let pressed = configuration.isPressed
            let role = configuration.role == .destructive ? Kind.destructive : kind
            configuration.label
                .font(controlSize == .small ? .callout : controlSize == .large ? .body.weight(.semibold) : .body)
                .padding(.horizontal, role == .plain ? 6 : controlSize == .large ? 18 : 12)
                .padding(.vertical, controlSize == .small ? 3 : controlSize == .large ? 9 : 5)
                .foregroundStyle(foreground(role))
                .background(
                    RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous)
                        .fill(fill(role, pressed: pressed))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous)
                        .strokeBorder(edge(role), lineWidth: role == .prominent ? 0.5 : 1)
                )
                .scaleEffect(pressed ? 0.97 : 1)
                .opacity(enabled ? 1 : 0.45)
                .contentShape(Rectangle())
                .onHover { h in withAnimation(Theme.hoverAnimation) { hovering = h && enabled } }
                .animation(.easeOut(duration: 0.1), value: pressed)
        }

        private func foreground(_ k: Kind) -> Color {
            switch k {
            case .prominent: return .white
            case .destructive: return Palette.critical
            default: return .primary
            }
        }

        private func fill(_ k: Kind, pressed: Bool) -> AnyShapeStyle {
            switch k {
            case .prominent:
                // The Halcyon theme's call to action is the kingfisher's orange.
                return theme.ctaFill(opacity: pressed ? 0.75 : hovering ? 0.9 : 1)
            case .destructive:
                return AnyShapeStyle(Palette.critical.opacity(pressed ? 0.2 : hovering ? 0.12 : 0.06))
            case .standard:
                return AnyShapeStyle(pressed ? Theme.pressFill : hovering ? Theme.hoverFill.opacity(1.6) : Theme.hoverFill.opacity(0.6))
            case .plain:
                return AnyShapeStyle(pressed ? Theme.pressFill : hovering ? Theme.hoverFill : .clear)
            }
        }

        private func edge(_ k: Kind) -> AnyShapeStyle {
            switch k {
            case .standard: return AnyShapeStyle(Theme.border)
            // A lit top edge makes the orange read as a raised button.
            case .prominent where theme.canvas != nil:
                return AnyShapeStyle(LinearGradient(colors: [Color.white.opacity(0.45), Color.white.opacity(0.05)],
                                                    startPoint: .top, endPoint: .bottom))
            default: return AnyShapeStyle(Color.clear)
            }
        }
    }
}

extension ButtonStyle where Self == PremiumButtonStyle {
    static var premium: PremiumButtonStyle { PremiumButtonStyle() }
    static var prominentPremium: PremiumButtonStyle { PremiumButtonStyle(kind: .prominent) }
    static var plainPremium: PremiumButtonStyle { PremiumButtonStyle(kind: .plain) }
}

// MARK: - Controls

/// Pill-style segmented control (Windows 11 / Claude feel): the selection slides between
/// options and every option highlights under the pointer.
struct PillPicker<Value: Hashable>: View {
    let options: [(value: Value, title: String, symbol: String?)]
    @Binding var selection: Value
    @Namespace private var ns
    @State private var hovered: Value?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { opt in
                let selected = opt.value == selection
                HStack(spacing: 6) {
                    if let s = opt.symbol { Image(systemName: s).imageScale(.small) }
                    Text(opt.title)
                }
                .font(.callout.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: Theme.smallRadius - 1, style: .continuous)
                            .fill(Theme.raisedFill)
                            .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius - 1, style: .continuous)
                                .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                            .matchedGeometryEffect(id: "pill", in: ns)
                    } else if hovered == opt.value {
                        RoundedRectangle(cornerRadius: Theme.smallRadius - 1, style: .continuous)
                            .fill(Theme.hoverFill)
                    }
                }
                .contentShape(Rectangle())
                .onHover { h in withAnimation(Theme.hoverAnimation) { hovered = h ? opt.value : (hovered == opt.value ? nil : hovered) } }
                // Select on mouse-down for an instant response; the pill slides quickly behind it.
                .gesture(DragGesture(minimumDistance: 0).onChanged { _ in
                    guard selection != opt.value else { return }
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.9)) { selection = opt.value }
                })
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: Theme.smallRadius + 2, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }
}

/// A slim rounded meter with the theme's gradient (wing blue to cyan under Halcyon), used for
/// fan speed.
struct MeterBar: View {
    var fraction: Double
    var tint: Color?
    @Environment(\.appTheme) private var theme

    var body: some View {
        Capsule().fill(Color.primary.opacity(0.08))
            .overlay(MeterFill(fraction: fraction, minimumWidth: 0).fill(gradient))
            .frame(height: 6)
        // No animation: values update every second, and a 0.4 s ease on each update kept
        // the window redrawing at display rate almost half the time.
    }

    private var gradient: LinearGradient {
        guard let color = tint else { return theme.meterGradient }
        return LinearGradient(colors: [color.opacity(0.75), color], startPoint: .leading, endPoint: .trailing)
    }
}

/// Small rounded tag ("Manual", "System", "ignored").
struct Tag: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.14)))
    }
}

/// Page header: the page's icon chip, a big title and an optional subtitle, at the top of each
/// main window page. The icon comes from the page (`pageSymbol`).
struct PageHeader: View {
    let title: String
    var subtitle: String?
    @Environment(\.pageSymbol) private var symbol

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            if let symbol { IconChip(symbol: symbol, size: 46) }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 26, weight: .bold, design: .rounded))
                if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Note: live numbers deliberately don't use `.contentTransition(.numericText())`. That
// transition blurs digits on the CPU for every frame, and with values changing every
// second it kept the app at ~50% CPU with the window open.

/// A search field drawn like the rest of the app: a magnifying glass on the card surface, and an
/// accent edge while you type. The system's rounded field is grey and square on a dark canvas.
struct SearchBox: View {
    @Binding var text: String
    var prompt = "Search"
    @FocusState private var focused: Bool
    @Environment(\.displayScale) private var scale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).imageScale(.small)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(shape.fill(Color.primary.opacity(0.06)))
        .overlay(shape.strokeBorder(focused ? Color.accentColor.opacity(0.8) : Theme.border.opacity(1.6),
                                    lineWidth: focused ? 1.5 : 1 / max(scale, 1)))
    }
}

/// Thin scroll bars that float over the content and fade out when you stop scrolling, in every
/// window, whatever "Show scroll bars" says in System Settings. With a mouse plugged in, macOS
/// otherwise gives each list a permanent grey gutter that cuts into the theme's canvas.
///
/// AppKit asks `NSScroller.preferredScrollerStyle` when it makes a scroll view and when the
/// setting changes, so answering `.overlay` there reaches every scroll view, SwiftUI's
/// included, at no cost while the app runs.
enum OverlayScrollers {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        let metaclass: AnyClass? = object_getClass(NSScroller.self)
        guard let metaclass,
              let original = class_getClassMethod(NSScroller.self, #selector(getter: NSScroller.preferredScrollerStyle)),
              let replacement = class_getClassMethod(NSScroller.self, #selector(NSScroller.halcyonPreferredScrollerStyle))
        else { return }
        // Added on the metaclass first, so only NSScroller's own answer changes.
        if class_addMethod(metaclass, method_getName(original), method_getImplementation(replacement),
                           method_getTypeEncoding(replacement)) {
            class_replaceMethod(metaclass, method_getName(replacement), method_getImplementation(original),
                                method_getTypeEncoding(original))
        } else {
            method_exchangeImplementations(original, replacement)
        }
    }
}

extension NSScroller {
    @objc class func halcyonPreferredScrollerStyle() -> NSScroller.Style { .overlay }
}
