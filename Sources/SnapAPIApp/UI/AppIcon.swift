import AppKit

/// The app icon, drawn in code: a webcam's lens on a graphite plate, inside the editor's crop brackets, with its lamp lit.
/// Self contained, so scripts/build-app.sh can compile it alone.
enum AppIcon {
    static func image(size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            draw(in: rect)
            return true
        }
    }

    private static func grey(_ w: CGFloat) -> NSColor { NSColor(srgbRed: w, green: w * 1.015, blue: w * 1.05, alpha: 1) }

    private static func disc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }

    static func draw(in rect: CGRect) {
        let s = rect.width / 1024
        let amber = NSColor(srgbRed: 0.98, green: 0.70, blue: 0.27, alpha: 1)
        // macOS icon grid: the plate is 824 of 1024.
        let plate = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
        let shape = NSBezierPath(roundedRect: plate, xRadius: 185 * s, yRadius: 185 * s)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.35)
        shadow.shadowBlurRadius = 24 * s
        shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
        shadow.set()
        grey(0.13).setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting: grey(0.23), ending: grey(0.12))?.draw(in: shape, angle: 90)
        NSColor(white: 1, alpha: 0.1).setStroke()
        shape.lineWidth = 3 * s
        shape.stroke()

        // Crop brackets.
        let r = plate.insetBy(dx: 128 * s, dy: 128 * s), arm = 120 * s
        let brackets = NSBezierPath()
        for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1, 1), (r.minX, r.maxY, 1, -1), (r.maxX, r.maxY, -1, -1)] {
            brackets.move(to: CGPoint(x: x + arm * dx, y: y))
            brackets.line(to: CGPoint(x: x, y: y))
            brackets.line(to: CGPoint(x: x, y: y + arm * dy))
        }
        brackets.lineWidth = 34 * s
        brackets.lineCapStyle = .round
        brackets.lineJoinStyle = .round
        grey(0.86).setStroke()
        brackets.stroke()

        // Lens.
        let x = 512 * s, y = 512 * s
        grey(0.07).setFill()
        disc(x, y, 196 * s).fill()
        NSGradient(starting: grey(0.42), ending: grey(0.2))?.draw(in: disc(x, y, 180 * s), angle: 90)
        grey(0.05).setFill()
        disc(x, y, 142 * s).fill()
        NSGradient(starting: grey(0.10), ending: grey(0.27))?.draw(in: disc(x, y, 104 * s), angle: 90)
        grey(0.04).setFill()
        disc(x, y, 52 * s).fill()
        NSColor(white: 1, alpha: 0.75).setFill()
        disc(x - 50 * s, y - 54 * s, 22 * s).fill()

        // The lamp.
        amber.setFill()
        disc(r.maxX - 62 * s, r.minY + 62 * s, 27 * s).fill()
    }
}
