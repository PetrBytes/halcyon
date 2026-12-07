import AppKit

extension NSImage {
    /// A copy drawn once into a small bitmap, `points` wide and high, at 2x so it stays sharp
    /// on Retina screens (and scales down cleanly on others).
    ///
    /// Use it for icons from `NSWorkspace.icon(forFile:)` and friends before showing them in a
    /// list that refreshes. Those images ask the system's icon service for pixels, over a
    /// round trip that blocks the main thread, every time SwiftUI draws them; a bitmap is
    /// drawn once and then costs nothing. (A Top Processes widget refreshing every two
    /// seconds spent most of its main-thread time waiting on that service.)
    public func bitmap(points: CGFloat) -> NSImage {
        let pixels = Int((points * 2).rounded())
        guard pixels > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return self }
        // Set before the context is made, so drawing in points fills all the pixels.
        rep.size = NSSize(width: points, height: points)
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return self }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        draw(in: NSRect(x: 0, y: 0, width: points, height: points), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
