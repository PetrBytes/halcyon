import AppKit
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
            .background(
                // No drop shadow on purpose: blurred shadows are re-rasterized on the CPU every
                // time live numbers animate. A fill + hairline border gives the same lift for free.
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .fill(hovering ? Theme.cardHoverFill : Theme.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .strokeBorder(hovering ? Color.accentColor.opacity(0.25) : Theme.border, lineWidth: 1)
            )
            .onHover { h in withAnimation(Theme.hoverAnimation) { hovering = h } }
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
        @State private var hovering = false

        var body: some View {
            let pressed = configuration.isPressed
            let role = configuration.role == .destructive ? Kind.destructive : kind
            configuration.label
                .font(controlSize == .small ? .callout : .body)
                .padding(.horizontal, role == .plain ? 6 : 12)
                .padding(.vertical, controlSize == .small ? 3 : 5)
                .foregroundStyle(foreground(role))
                .background(
                    RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous)
                        .fill(fill(role, pressed: pressed))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous)
                        .strokeBorder(role == .standard ? Theme.border : .clear, lineWidth: 1)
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
            case .destructive: return .red
            default: return .primary
            }
        }

        private func fill(_ k: Kind, pressed: Bool) -> Color {
            switch k {
            case .prominent:
                return Color.accentColor.opacity(pressed ? 0.75 : hovering ? 0.9 : 1)
            case .destructive:
                return Color.red.opacity(pressed ? 0.2 : hovering ? 0.12 : 0.06)
            case .standard:
                return pressed ? Theme.pressFill : hovering ? Theme.hoverFill.opacity(1.6) : Theme.hoverFill.opacity(0.6)
            case .plain:
                return pressed ? Theme.pressFill : hovering ? Theme.hoverFill : .clear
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

/// A slim rounded meter with an accent gradient, used for fan speed.
struct MeterBar: View {
    var fraction: Double
    var tint: Color = .accentColor

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(0, min(1, fraction)) * geo.size.width)
            }
        }
        .frame(height: 6)
        // No animation: values update every second, and a 0.4 s ease on each update kept
        // the window redrawing at display rate almost half the time.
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

/// Page header: big title plus an optional subtitle, used at the top of each page.
struct PageHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 22, weight: .semibold, design: .rounded))
            if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Note: live numbers deliberately don't use `.contentTransition(.numericText())`. That
// transition blurs digits on the CPU for every frame, and with values changing every
// second it kept the app at ~50% CPU with the window open.
