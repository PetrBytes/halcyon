import AppKit

/// Halcyon's kingfisher as a one-colour template image, for the menu bar. Drawn from the same
/// outlines as the app icon (assets/brand/halcyon-icon.svg), so it stays sharp at any scale,
/// and macOS tints it like any other menu bar icon.
enum BrandGlyph {
    /// About as tall as the menu bar's SF Symbols.
    static let menuBar = image(height: 15)

    /// The outlines in the icon's 1024 grid (before the icon centres them), back to front.
    private static let farWing = "M 606,428 C 598,352 568,272 526,212 C 514,196 494,202 498,222 C 516,300 532,368 556,436 Z"
    private static let tail = "M 340,528 L 284,566 C 300,580 330,582 352,572 Z"
    private static let body = "M 692,398 C 668,350 602,342 566,372 C 520,410 430,468 330,532 L 300,562 C 340,576 384,576 424,566 C 500,622 622,604 666,526 C 686,496 700,476 704,462 Z"
    private static let bill = "M 692,398 C 750,410 818,428 880,450 C 822,458 762,462 704,462 C 694,442 690,420 692,398 Z"
    private static let nearWing = "M 610,440 C 566,356 470,248 352,188 C 330,178 308,188 314,208 C 344,290 398,372 476,470 C 528,474 576,462 610,440 Z"
    /// Where the bird is in that grid.
    private static let bounds = CGRect(x: 282, y: 182, width: 600, height: 419)

    static func image(height: CGFloat) -> NSImage {
        let scale = height / bounds.height
        let size = NSSize(width: (bounds.width * scale).rounded(.up), height: height)
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -bounds.minX, y: -bounds.minY)
            context.setFillColor(NSColor.black.cgColor)
            for outline in [farWing, tail, body, bill] {
                context.addPath(path(outline))
                context.fillPath()
            }
            // A thin gap around the near wing and an eye keep the shape readable in one colour.
            context.setBlendMode(.clear)
            context.setLineWidth(1.1 / scale)
            context.addPath(path(nearWing))
            context.strokePath()
            context.addEllipse(in: CGRect(x: 650 - 20, y: 396 - 20, width: 40, height: 40))
            context.fillPath()
            context.setBlendMode(.normal)
            context.addPath(path(nearWing))
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Halcyon"
        return image
    }

    /// A CGPath from SVG path data made of absolute M, L, C and Z commands (all these use).
    static func path(_ data: String) -> CGPath {
        let path = CGMutablePath()
        var command: Character = " "
        var numbers: [CGFloat] = []
        var token = ""

        func endToken() {
            if let value = Double(token) { numbers.append(CGFloat(value)) }
            token = ""
        }
        func run() {
            switch command {
            case "M", "L":
                var i = 0
                while i + 1 < numbers.count {
                    let point = CGPoint(x: numbers[i], y: numbers[i + 1])
                    if command == "M" && i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    i += 2
                }
            case "C":
                var i = 0
                while i + 5 < numbers.count {
                    path.addCurve(to: CGPoint(x: numbers[i + 4], y: numbers[i + 5]),
                                  control1: CGPoint(x: numbers[i], y: numbers[i + 1]),
                                  control2: CGPoint(x: numbers[i + 2], y: numbers[i + 3]))
                    i += 6
                }
            case "Z":
                path.closeSubpath()
            default:
                break
            }
            numbers.removeAll()
        }

        for character in data {
            if character.isLetter {
                endToken()
                run()
                command = character
            } else if character == "," || character == " " {
                endToken()
            } else if character == "-" && !token.isEmpty {
                endToken()
                token = "-"
            } else {
                token.append(character)
            }
        }
        endToken()
        run()
        return path
    }
}
