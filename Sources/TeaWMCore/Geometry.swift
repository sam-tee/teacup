import Foundation

// The core's own geometry, so no CoreGraphics type leaks into the model and the JSON stays
// flat. Coordinates are AX (global display) coordinates: origin at the top left of the
// primary display, y running down, in points.

public struct Point: Codable, Hashable, Sendable, CustomStringConvertible {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public func distance(to other: Point) -> Double {
        ((x - other.x) * (x - other.x) + (y - other.y) * (y - other.y)).squareRoot()
    }

    public var description: String { "(\(fmt(x)), \(fmt(y)))" }
}

public struct Size: Codable, Hashable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// A rectangle with its origin at the top left. Stored flat (`x`, `y`, `width`, `height`)
/// so the `--json` output reads naturally.
public struct Rect: Codable, Hashable, Sendable, CustomStringConvertible {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(origin: Point, size: Size) {
        self.init(x: origin.x, y: origin.y, width: size.width, height: size.height)
    }

    public var origin: Point { Point(x: x, y: y) }
    public var size: Size { Size(width: width, height: height) }
    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
    public var centre: Point { Point(x: midX, y: midY) }

    /// Half-open, like a pixel grid: the right and bottom edges belong to the next rectangle,
    /// so adjacent columns never both claim the pointer.
    public func contains(_ p: Point) -> Bool {
        p.x >= minX && p.x < maxX && p.y >= minY && p.y < maxY
    }

    /// Whether `other` lies inside this one, allowing `tolerance` points of overhang.
    public func contains(_ other: Rect, tolerance: Double = 0.5) -> Bool {
        other.minX >= minX - tolerance && other.maxX <= maxX + tolerance
            && other.minY >= minY - tolerance && other.maxY <= maxY + tolerance
    }

    public func insetBy(_ d: Double) -> Rect {
        Rect(x: x + d, y: y + d, width: max(0, width - 2 * d), height: max(0, height - 2 * d))
    }

    /// Edges rounded to whole points. Target frames are always rounded: windows land on
    /// whole points anyway, and comparing a read-back frame with an unrounded ⅓ width would
    /// look like a refusal (3.4) and start a widen–set–report loop.
    public func rounded() -> Rect {
        let l = minX.rounded(), t = minY.rounded(), r = maxX.rounded(), b = maxY.rounded()
        return Rect(x: l, y: t, width: r - l, height: b - t)
    }

    /// Equal to within `tolerance` points on every edge.
    public func isClose(to other: Rect, tolerance: Double = 1) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance
            && abs(maxX - other.maxX) <= tolerance && abs(maxY - other.maxY) <= tolerance
    }

    /// Moved and, if need be, shrunk so it lies inside `bounds`.
    public func clamped(into bounds: Rect) -> Rect {
        let w = min(width, bounds.width), h = min(height, bounds.height)
        let nx = min(max(x, bounds.minX), bounds.maxX - w)
        let ny = min(max(y, bounds.minY), bounds.maxY - h)
        return Rect(x: nx, y: ny, width: w, height: h)
    }

    public var description: String { "(\(fmt(x)), \(fmt(y)), \(fmt(width))×\(fmt(height)))" }
}

private func fmt(_ v: Double) -> String {
    v == v.rounded() ? String(Int(v)) : String(v)
}
