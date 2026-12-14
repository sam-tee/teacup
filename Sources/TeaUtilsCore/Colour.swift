import Foundation

// Pure: Foundation only. Ported from mac-utils' MacUtilsCore/Colour.swift.

/// An 8-bit sRGB colour.
public struct RGB: Equatable, Hashable, Sendable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    public var hex: String { String(format: "#%02X%02X%02X", r, g, b) }

    /// WCAG relative luminance, 0…1.
    public var luminance: Double {
        func lin(_ c: UInt8) -> Double {
            let v = Double(c) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    /// Whether black text reads better than white on this colour.
    public var prefersDarkText: Bool {
        // Contrast against black and against white: (L+0.05)/0.05 and 1.05/(L+0.05).
        let l = luminance
        return (l + 0.05) / 0.05 > 1.05 / (l + 0.05)
    }

    /// Hue (0…360), saturation and lightness (0…100).
    public var hsl: (h: Double, s: Double, l: Double) {
        let r = Double(self.r) / 255, g = Double(self.g) / 255, b = Double(self.b) / 255
        let maxC = max(r, g, b), minC = min(r, g, b)
        let l = (maxC + minC) / 2
        let d = maxC - minC
        guard d > 0 else { return (0, 0, l * 100) }
        let s = d / (1 - abs(2 * l - 1))
        var h: Double
        switch maxC {
        case r: h = ((g - b) / d).truncatingRemainder(dividingBy: 6)
        case g: h = (b - r) / d + 2
        default: h = (r - g) / d + 4
        }
        h *= 60
        if h < 0 { h += 360 }
        return (h, s * 100, l * 100)
    }
}

/// How `colour` prints (and copies) a colour: `[colour] format` and `--format`.
public enum ColourFormat: String, CaseIterable, Sendable {
    case hex
    case rgb
    case hsl
    case json

    public func format(_ c: RGB) -> String {
        switch self {
        case .hex:
            return c.hex
        case .rgb:
            return "rgb(\(c.r), \(c.g), \(c.b))"
        case .hsl:
            let (h, s, l) = c.hsl
            return "hsl(\(Int(h.rounded()) % 360), \(Int(s.rounded()))%, \(Int(l.rounded()))%)"
        case .json:
            return #"{"hex":"\#(c.hex)","r":\#(c.r),"g":\#(c.g),"b":\#(c.b)}"#
        }
    }
}
