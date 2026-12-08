import AppKit
import HUDKit
import QuartzCore
import SwiftUI

/// Halcyon's own colours, taken from the kingfisher in the app icon: the blues of its wings, a
/// bright cyan highlight and the warm orange of its breast, over a deep night blue. The values
/// live in `Palette` (HUDKit, Display P3), so the widgets and the PC session share them.
///
/// The Halcyon theme (the default) uses them: wing blue for selection and meters, the orange
/// for the one call to action on a page, the night blue with stars behind it all.
enum Brand {
    static let night = Palette.night
    static let navy = Palette.navy
    static let deepBlue = Palette.deepBlue
    static let blue = Palette.wing
    static let cyan = Palette.cyan
    static let ember = Palette.ember
    static let flame = Palette.flame

    /// The theme's accent (controls, selection, links).
    static let accent = Palette.nsP3(0.090, 0.560, 0.960)

    /// The call to action: Boost, Install, Pair.
    static let emberGradient = LinearGradient(colors: [ember, flame], startPoint: .top, endPoint: .bottom)
    /// Icon chips and highlights.
    static let wingGradient = LinearGradient(colors: [cyan, blue, deepBlue],
                                             startPoint: .topLeading, endPoint: .bottomTrailing)
    /// Meters, left to right.
    static let meterGradient = LinearGradient(colors: [blue, cyan], startPoint: .leading, endPoint: .trailing)
}

extension HUDAppearance {
    /// The Halcyon theme's widgets: a night-blue wash over the glass, a wing-blue edge, cyan
    /// icons and meters.
    static let halcyon = HUDAppearance(accent: Brand.cyan,
                                       washTop: Brand.navy.opacity(0.40),
                                       washBottom: Brand.night.opacity(0.55),
                                       border: Brand.blue.opacity(0.30),
                                       meter: Brand.cyan)

    /// The Midnight theme's widgets: an indigo wash, a periwinkle edge and meters.
    static let midnight = HUDAppearance(accent: Palette.lilac,
                                        washTop: Palette.indigo.opacity(0.26),
                                        washBottom: Palette.midnight.opacity(0.60),
                                        border: Palette.periwinkle.opacity(0.30),
                                        meter: Palette.periwinkle)
}

// MARK: - Environment

private struct BrandedKey: EnvironmentKey { static let defaultValue = false }
private struct AppThemeKey: EnvironmentKey { static let defaultValue = AppTheme.named(AppTheme.defaultID) }
private struct PageSymbolKey: EnvironmentKey { static let defaultValue: String? = nil }

extension EnvironmentValues {
    /// True under the Halcyon theme: call-to-action buttons turn orange, meters and icon chips
    /// take the wing gradient, cards get a lit edge.
    var branded: Bool {
        get { self[BrandedKey.self] }
        set { self[BrandedKey.self] = newValue }
    }

    /// The theme in use: its accent, gradients and canvas. Set by `.themed()`.
    var appTheme: AppTheme {
        get { self[AppThemeKey.self] }
        set { self[AppThemeKey.self] = newValue }
    }

    /// The symbol of the main window page being shown, for its header's icon chip.
    var pageSymbol: String? {
        get { self[PageSymbolKey.self] }
        set { self[PageSymbolKey.self] = newValue }
    }
}

// MARK: - Backdrop

/// A theme's window background (Halcyon and Midnight): the canvas colour, a soft glow of the
/// accent at the top, a faint warm one at the bottom, and, under Halcyon, stars. The gradients
/// are drawn once; see `Starfield` for what the stars cost. Themes without a canvas draw nothing.
struct Backdrop: View {
    /// Stars may twinkle (main window). The menu bar panel keeps them still.
    var twinkle = true
    @Environment(\.appTheme) private var theme

    var body: some View {
        if let canvas = theme.canvas {
            ZStack {
                canvas.base
                RadialGradient(colors: [canvas.glow, canvas.glow.opacity(0)],
                               center: UnitPoint(x: 0.3, y: -0.15), startRadius: 0, endRadius: 560)
                if let warm = canvas.warmGlow {
                    RadialGradient(colors: [warm, warm.opacity(0)],
                                   center: UnitPoint(x: 1.0, y: 1.1), startRadius: 0, endRadius: 480)
                }
                if canvas.stars { Starfield(twinkle: twinkle) }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

enum StarfieldPreferences {
    /// "Twinkling stars" in Settings › Appearance.
    static let twinkleKey = "appearance.stars.twinkle"
}

/// The stars behind the Halcyon theme.
///
/// Each star is a tiny Core Animation layer: no image to draw or keep in memory, and nothing
/// to redraw when the window changes size, as the sky is pinned to the window's top left
/// corner. A few brighter stars twinkle. That animation runs in the system's render server,
/// not in Halcyon, at about ten frames a second, and only while the window is the key window
/// and on screen: behind other apps, hidden or minimised, with Reduce Motion on, or with
/// "Twinkling stars" off, there is no animation at all and the stars simply stay still.
struct Starfield: NSViewRepresentable {
    var twinkle = true
    @AppStorage(StarfieldPreferences.twinkleKey) private var twinkleSetting = true

    func makeNSView(context: Context) -> StarfieldView { StarfieldView() }

    func updateNSView(_ view: StarfieldView, context: Context) {
        view.allowsTwinkle = twinkle && twinkleSetting
    }
}

final class StarfieldView: NSView {
    var allowsTwinkle = false {
        didSet { if allowsTwinkle != oldValue { updateTwinkle() } }
    }

    /// Stars are placed on a fixed sky this big (points, measured from the top left), so
    /// resizing the window shows more or less of the same sky instead of moving the stars.
    private static let sky = CGSize(width: 2600, height: 1700)
    private static let faintStars: [Star] = makeStars(count: 700, seed: 0x48414C4359, bright: false)
    private static let brightStars: [Star] = makeStars(count: 55, seed: 0x4B494E47, bright: true)

    /// Holds the stars, pinned to the view's top left corner.
    private let skyLayer = CALayer()
    private var skySize = CGSize.zero
    private var twinklingDots: [CALayer] = []
    private var twinkling = false
    private var observers: [NSObjectProtocol] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        skyLayer.anchorPoint = .zero
        layer?.addSublayer(skyLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        // New stars only when the window outgrows the part of the sky already placed.
        if bounds.width > skySize.width || bounds.height > skySize.height { placeStars(covering: bounds.size) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Layer y counts from the bottom: keep the sky's top edge at the view's top edge.
        skyLayer.frame = CGRect(x: 0, y: bounds.height - skySize.height, width: skySize.width, height: skySize.height)
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        if let window {
            let names: [Notification.Name] = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                                              NSWindow.didChangeOcclusionStateNotification,
                                              NSWindow.didMiniaturizeNotification, NSWindow.willCloseNotification]
            for name in names {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                    [weak self] _ in
                    MainActor.assumeIsolated { self?.updateTwinkle() }
                })
            }
        }
        updateTwinkle()
    }

    // MARK: Stars

    private struct Star {
        var x: CGFloat
        var y: CGFloat
        var radius: CGFloat
        var alpha: CGFloat
        var warm: Bool
    }

    private static func makeStars(count: Int, seed: UInt64, bright: Bool) -> [Star] {
        var random = StarRandom(seed: seed)
        return (0..<count).map { _ in
            let size = random.next()
            return Star(x: random.next() * sky.width, y: random.next() * sky.height,
                        // Faint stars are mostly tiny, a few a little larger.
                        radius: bright ? 0.9 + size * 0.6 : 0.35 + size * size * size * 0.8,
                        alpha: bright ? 0.55 + random.next() * 0.35 : 0.14 + random.next() * 0.42,
                        warm: random.next() < (bright ? 0.2 : 0.12))
        }
    }

    private func placeStars(covering size: CGSize) {
        // Rounded up generously, so a window being resized adds stars only now and then.
        skySize = CGSize(width: min(Self.sky.width, max(400, (size.width / 400).rounded(.up) * 400)),
                         height: min(Self.sky.height, max(400, (size.height / 400).rounded(.up) * 400)))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        skyLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        for star in Self.faintStars { _ = addDot(star) }
        twinklingDots = Self.brightStars.compactMap(addDot)
        CATransaction.commit()
        if twinkling { startTwinkle() }
    }

    /// A round layer for a star inside the placed sky, or nil for one outside it.
    private func addDot(_ star: Star) -> CALayer? {
        guard star.x < skySize.width, star.y < skySize.height else { return nil }
        let dot = CALayer()
        dot.frame = CGRect(x: star.x - star.radius, y: skySize.height - star.y - star.radius,
                           width: star.radius * 2, height: star.radius * 2)
        dot.cornerRadius = star.radius
        dot.backgroundColor = star.warm ? CGColor(red: 1.0, green: 0.82, blue: 0.62, alpha: 1)
                                        : CGColor(red: 0.86, green: 0.93, blue: 1.0, alpha: 1)
        dot.opacity = Float(star.alpha)
        skyLayer.addSublayer(dot)
        return dot
    }

    // MARK: Twinkle

    /// Perf runs only: twinkle in a window that isn't key (see `DebugHooks`).
    static var ignoresKeyWindow = false

    private var shouldTwinkle: Bool {
        guard allowsTwinkle, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let window else { return false }
        return (window.isKeyWindow || Self.ignoresKeyWindow) && window.isVisible && !window.isMiniaturized
            && window.occlusionState.contains(.visible)
    }

    private func updateTwinkle() {
        let wanted = shouldTwinkle
        guard wanted != twinkling else { return }
        twinkling = wanted
        DebugHooks.log("stars \(wanted ? "twinkling" : "still") in \(window?.identifier?.rawValue ?? "a window")")
        if wanted { startTwinkle() } else { stopTwinkle() }
    }

    private func startTwinkle() {
        var random = StarRandom(seed: UInt64(CACurrentMediaTime() * 1000))
        let now = CACurrentMediaTime()
        for dot in twinklingDots {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = dot.opacity
            fade.toValue = Float(0.08 + random.next() * 0.2)
            fade.duration = 1.6 + Double(random.next()) * 2.8
            fade.autoreverses = true
            fade.repeatCount = .infinity
            fade.beginTime = now + Double(random.next()) * 3
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            // Slow fades look the same at ten frames a second and cost far less to show.
            fade.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 10)
            dot.add(fade, forKey: "twinkle")
        }
    }

    /// Takes every animation away, so a window in the background costs nothing at all.
    private func stopTwinkle() {
        for dot in twinklingDots { dot.removeAnimation(forKey: "twinkle") }
    }
}

/// A small seeded random number generator (SplitMix64), so the sky is the same every time.
private struct StarRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    /// 0 ..< 1
    mutating func next() -> CGFloat {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return CGFloat(z >> 11) / CGFloat(UInt64(1) << 53)
    }
}

// MARK: - Shared pieces

/// A rounded square with a white symbol on the wing gradient (the accent colour outside the
/// Halcyon theme): page headers, hero screens, the sidebar.
struct IconChip: View {
    let symbol: String
    var size: CGFloat = 34
    @Environment(\.appTheme) private var theme

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .fill(theme.chipFill))
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

/// What a `HeroState` shows above its title.
enum HeroArt {
    case appIcon
    case symbol(String)
}

/// A big welcome for a page with nothing on it yet (no PC paired, no curves): the app icon or
/// a symbol, a large title, a line or two on what to do, and buttons, the first of which is
/// the call to action.
struct HeroState<Actions: View>: View {
    var art: HeroArt = .appIcon
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            switch art {
            case .appIcon:
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 104, height: 104)
                    .accessibilityHidden(true)
            case .symbol(let name):
                IconChip(symbol: name, size: 84)
                    .padding(.bottom, 6)
            }
            Text(title)
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
            Text(message)
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            HStack(spacing: 10) { actions }
                .controlSize(.large)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }
}

/// Lets a theme's canvas (Halcyon, Midnight) show through a List, Form or Table; other themes
/// keep the system's background.
struct SeeThroughScrollBackground: ViewModifier {
    @Environment(\.appTheme) private var theme

    func body(content: Content) -> some View {
        content.scrollContentBackground(theme.canvas != nil ? .hidden : .automatic)
    }
}

extension View {
    func seeThroughUnderTheme() -> some View { modifier(SeeThroughScrollBackground()) }
}
