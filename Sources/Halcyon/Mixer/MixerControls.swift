import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A volume slider in the app's style: a slim track that thickens under the pointer, an
/// accent fill, an optional live level glow inside the fill, and a soft detent at 100% when
/// the range allows boosting. Drag anywhere on it; double-click resets to 100%.
struct VolumeSlider: View {
    @Binding var value: Double
    var maxValue: Double = 1
    /// Live output level 0...1 (remote meters), drawn inside the fill.
    var level: Double?
    var muted = false
    var tint: Color = .accentColor

    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let fraction = min(max(value / maxValue, 0), 1)
            let track: CGFloat = hovering || dragging ? 8 : 6
            let knob: CGFloat = dragging ? 16 : 14
            let fill = muted ? Color.secondary.opacity(0.45) : tint
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1)).frame(height: track)
                Capsule().fill(fill.opacity(0.9))
                    .frame(width: max(track, width * fraction), height: track)
                if let level, !muted, level > 0.001 {
                    Capsule().fill(Color.white.opacity(0.45))
                        .frame(width: max(0, width * fraction * min(level, 1)), height: max(2, track - 4))
                        .padding(.leading, 2)
                }
                if maxValue > 1 {
                    Capsule().fill(Color.primary.opacity(0.28))
                        .frame(width: 2, height: track + 6)
                        .offset(x: width / maxValue - 1)
                }
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.14), lineWidth: 0.5))
                    .frame(width: knob, height: knob)
                    .offset(x: fraction * (width - knob))
                    .opacity(hovering || dragging ? 1 : 0.92)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        dragging = true
                        var v = Double(min(max((g.location.x - knob / 2) / max(width - knob, 1), 0), 1)) * maxValue
                        if maxValue > 1, abs(v - 1) < 0.035 * maxValue { v = 1 }   // detent at 100%
                        if abs(v - value) > 0.0005 { value = v }
                    }
                    .onEnded { _ in dragging = false }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { value = 1 })
            .onHover { h in withAnimation(Theme.hoverAnimation) { hovering = h } }
            .animation(.easeOut(duration: 0.12), value: dragging)
        }
        .frame(height: 20)
        .accessibilityElement()
        .accessibilityLabel("Volume")
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(maxValue, value + 0.05)
            case .decrement: value = max(0, value - 0.05)
            @unknown default: break
            }
        }
    }
}

/// Round speaker button that shows and toggles mute.
struct MuteButton: View {
    let muted: Bool
    var level: Double = 1
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(muted ? Color.red : Color.secondary)
                .frame(width: 26, height: 26)
                .contentTransition(.identity)
        }
        .buttonStyle(.plainPremium)
        .help(muted ? "Unmute" : "Mute")
        .accessibilityLabel(muted ? "Unmute" : "Mute")
    }

    private var symbol: String {
        if muted { return "speaker.slash.fill" }
        switch level {
        case ..<0.01: return "speaker.fill"
        case ..<0.34: return "speaker.wave.1.fill"
        case ..<0.67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }
}

/// One mixer line: icon, name, percentage, slider and mute.
struct MixerRow<Icon: View>: View {
    let title: String
    var subtitle: String?
    @Binding var value: Double
    var maxValue: Double = 1
    var level: Double?
    let muted: Bool
    var isActive = false
    let onToggleMute: () -> Void
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        HStack(spacing: 10) {
            icon()
                .frame(width: 28, height: 28)
                .opacity(muted ? 0.55 : 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(title).font(.callout.weight(.medium)).lineLimit(1)
                    if isActive {
                        Image(systemName: "waveform")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                            .help("Playing now")
                    }
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(muted ? "Muted" : "\(Int((value * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(value > 1.001 && !muted ? Color.orange : Color.secondary)
                }
                VolumeSlider(value: $value, maxValue: maxValue, level: level, muted: muted)
            }
            MuteButton(muted: muted, level: value, action: onToggleMute)
        }
        .padding(.vertical, 3)
    }
}

/// App icons by bundle path, cached (icons are the most expensive thing in a mixer row).
enum AppIcons {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(for url: URL?) -> NSImage {
        guard let url else { return generic }
        let key = url.path as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        image.size = NSSize(width: 32, height: 32)
        cache.setObject(image, forKey: key)
        return image
    }

    /// Decodes a small base64 PNG sent by the PC, cached by key. Anything that isn't a PNG
    /// of a sane size is dropped before an image decoder sees it.
    static func remoteIcon(_ base64: String?, key: String) -> NSImage? {
        let cacheKey = "remote:\(key)" as NSString
        if let hit = cache.object(forKey: cacheKey) { return hit }
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard let base64, base64.count <= 88_000, let data = Data(base64Encoded: base64),
              data.count <= 64 * 1024, data.starts(with: pngSignature),
              let image = NSImage(data: data) else { return nil }
        image.size = NSSize(width: 32, height: 32)
        cache.setObject(image, forKey: cacheKey)
        return image
    }

    static let generic: NSImage = {
        let image = NSWorkspace.shared.icon(for: .applicationBundle)
        image.size = NSSize(width: 32, height: 32)
        return image
    }()
}

/// A rounded tile holding an SF Symbol, for devices and channels.
struct SymbolTile: View {
    let symbol: String
    var tint: Color = .accentColor

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 28, height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint.opacity(0.14)))
    }
}

/// Small uppercase section label.
struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
    }
}
