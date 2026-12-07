// Draws the MacFanControl app icon (original artwork) at 1024x1024 and writes a PNG.
// Usage: swift scripts/make-icon.swift icon_1024.png  (then see scripts/make-icns.sh)
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// macOS icon grid: ~824pt body centred in 1024 canvas, corner radius ~185.
let inset: CGFloat = 100
let body = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let squircle = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

// Drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
ctx.addPath(squircle); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
ctx.restoreGState()

// Background gradient: deep navy -> teal
ctx.saveGState()
ctx.addPath(squircle); ctx.clip()
let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [NSColor(red: 0.05, green: 0.12, blue: 0.30, alpha: 1).cgColor,
                             NSColor(red: 0.04, green: 0.55, blue: 0.70, alpha: 1).cgColor] as CFArray,
                    locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: inset), end: CGPoint(x: size, y: size - inset), options: [])

// Warm glow bottom-right (heat being pulled away)
let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                      colors: [NSColor(red: 1.0, green: 0.55, blue: 0.2, alpha: 0.55).cgColor,
                               NSColor(red: 1.0, green: 0.55, blue: 0.2, alpha: 0.0).cgColor] as CFArray,
                      locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 800, y: 200), startRadius: 0,
                       endCenter: CGPoint(x: 800, y: 200), endRadius: 420, options: [])

// Fan ring
let c = CGPoint(x: size / 2, y: size / 2)
ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
ctx.setLineWidth(22)
ctx.strokeEllipse(in: CGRect(x: c.x - 330, y: c.y - 330, width: 660, height: 660))

// Six swept blades
let blades = 6
for i in 0..<blades {
    ctx.saveGState()
    ctx.translateBy(x: c.x, y: c.y)
    ctx.rotate(by: CGFloat(i) * 2 * .pi / CGFloat(blades))
    let p = CGMutablePath()
    p.move(to: CGPoint(x: -20, y: 80))
    p.addCurve(to: CGPoint(x: 120, y: 290), control1: CGPoint(x: -30, y: 180), control2: CGPoint(x: 30, y: 270))
    p.addCurve(to: CGPoint(x: 200, y: 245), control1: CGPoint(x: 160, y: 300), control2: CGPoint(x: 195, y: 280))
    p.addCurve(to: CGPoint(x: 40, y: 70), control1: CGPoint(x: 170, y: 160), control2: CGPoint(x: 100, y: 90))
    p.closeSubpath()
    ctx.addPath(p)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.93).cgColor)
    ctx.fillPath()
    ctx.restoreGState()
}

// Hub
ctx.setFillColor(NSColor(red: 0.06, green: 0.20, blue: 0.40, alpha: 1).cgColor)
ctx.fillEllipse(in: CGRect(x: c.x - 92, y: c.y - 92, width: 184, height: 184))
ctx.setFillColor(NSColor.white.cgColor)
ctx.fillEllipse(in: CGRect(x: c.x - 46, y: c.y - 46, width: 92, height: 92))

// Subtle top highlight
let hl = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [NSColor.white.withAlphaComponent(0.18).cgColor,
                             NSColor.white.withAlphaComponent(0.0).cgColor] as CFArray,
                    locations: [0, 1])!
ctx.drawLinearGradient(hl, start: CGPoint(x: 0, y: size - inset), end: CGPoint(x: 0, y: size / 2), options: [])
ctx.restoreGState()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
