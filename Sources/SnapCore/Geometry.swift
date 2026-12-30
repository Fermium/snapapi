import CoreGraphics
import Foundation

/// A rectangle in fractions of its container, origin at the top left.
public struct UnitRect: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let full = UnitRect(x: 0, y: 0, width: 1, height: 1)

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// The same part of the scene after the container turns a quarter clockwise.
    var turned: UnitRect { UnitRect(x: 1 - maxY, y: x, width: height, height: width).clamped }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    public func contains(x px: Double, y py: Double) -> Bool {
        px >= x && px <= maxX && py >= y && py <= maxY
    }

    /// The part inside the container. Values that aren't numbers give the full frame.
    public var clamped: UnitRect {
        guard [x, y, width, height].allSatisfy(\.isFinite) else { return .full }
        let left = min(max(x, 0), 1), top = min(max(y, 0), 1)
        return UnitRect(x: left, y: top, width: min(max(maxX, left), 1) - left, height: min(max(maxY, top), 1) - top)
    }

    /// The nearest whole pixels, at least one.
    public func pixels(width w: Int, height h: Int) -> CGRect {
        let c = clamped
        let left = min(Int((c.x * Double(w)).rounded()), w - 1), top = min(Int((c.y * Double(h)).rounded()), h - 1)
        let right = max(left + 1, Int((c.maxX * Double(w)).rounded())), bottom = max(top + 1, Int((c.maxY * Double(h)).rounded()))
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// Whole pixels that cover the rectangle completely, so a mask never leaves a sliver uncovered.
    public func coveringPixels(width w: Int, height h: Int) -> CGRect {
        let c = clamped
        // Arithmetic noise, a millionth of a pixel, isn't a partial pixel.
        let noise = 1e-6
        let left = (c.x * Double(w) + noise).rounded(.down), top = (c.y * Double(h) + noise).rounded(.down)
        let right = (c.maxX * Double(w) - noise).rounded(.up), bottom = (c.maxY * Double(h) - noise).rounded(.up)
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

/// What a drag holds: the middle (0, 0), or an edge or corner by direction.
public struct DragHandle: Hashable, Sendable {
    public var dx: Int
    public var dy: Int

    public init(dx: Int, dy: Int) {
        self.dx = dx
        self.dy = dy
    }

    public static let move = DragHandle(dx: 0, dy: 0)
    public static let corners = [DragHandle(dx: -1, dy: -1), DragHandle(dx: 1, dy: -1), DragHandle(dx: -1, dy: 1), DragHandle(dx: 1, dy: 1)]
    public static let edges = [DragHandle(dx: 0, dy: -1), DragHandle(dx: 0, dy: 1), DragHandle(dx: -1, dy: 0), DragHandle(dx: 1, dy: 0)]
}

public extension UnitRect {
    /// The rectangle after dragging `handle` by (tx, ty), kept inside `bounds`.
    /// With `aspect` (height over width, in the same units) corners keep the proportions.
    func dragged(_ handle: DragHandle, x tx: Double, y ty: Double, in bounds: UnitRect = .full,
                 minimum: Double = 0.02, aspect: Double? = nil) -> UnitRect {
        if handle == .move {
            return UnitRect(x: min(max(x + tx, bounds.x), max(bounds.x, bounds.maxX - width)),
                            y: min(max(y + ty, bounds.y), max(bounds.y, bounds.maxY - height)),
                            width: width, height: height)
        }
        if let aspect, aspect > 0 {
            guard handle.dx != 0, handle.dy != 0 else { return self }
            let wanted = max(width + Double(handle.dx) * tx, (height + Double(handle.dy) * ty) / aspect)
            let roomX = handle.dx > 0 ? bounds.maxX - x : maxX - bounds.x
            let roomY = handle.dy > 0 ? bounds.maxY - y : maxY - bounds.y
            let w = max(min(wanted, roomX, roomY / aspect), min(minimum, roomX, roomY / aspect))
            let h = w * aspect
            return UnitRect(x: handle.dx > 0 ? x : maxX - w, y: handle.dy > 0 ? y : maxY - h, width: w, height: h)
        }
        var left = x, right = maxX, top = y, bottom = maxY
        if handle.dx < 0 { left = min(max(left + tx, bounds.x), right - minimum) }
        if handle.dx > 0 { right = max(min(right + tx, bounds.maxX), left + minimum) }
        if handle.dy < 0 { top = min(max(top + ty, bounds.y), bottom - minimum) }
        if handle.dy > 0 { bottom = max(min(bottom + ty, bounds.maxY), top + minimum) }
        return UnitRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// The rectangle between two points, inside the container.
    static func between(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> UnitRect {
        UnitRect(x: min(ax, bx), y: min(ay, by), width: abs(ax - bx), height: abs(ay - by)).clamped
    }
}
