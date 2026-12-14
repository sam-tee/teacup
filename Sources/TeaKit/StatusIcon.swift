import AppKit

/// Menubar icon: a teacup (bowl on the right, looped handle on the left), as a template
/// image so it follows the menubar's appearance. Steaming while a module says so (sleep
/// suspend is on).
enum StatusIcon {
    static let size = NSSize(width: 20, height: 18)

    static func image(steaming: Bool = false, accessibilityDescription: String) -> NSImage {
        let image = NSImage(size: size, flipped: false) { _ in
            drawCup()
            if steaming { drawSteam() }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription
        return image
    }

    // Cup geometry in points (bottom-left origin).
    private static let cupLeft: CGFloat = 1.5
    private static let cupRight: CGFloat = 18.5
    private static let cupBottom: CGFloat = 1
    private static let cupTop: CGFloat = 11.8
    private static var bowlLeft: CGFloat { cupLeft + (cupRight - cupLeft) * 0.24 }
    private static var bowlCentre: CGFloat { (bowlLeft + cupRight) / 2 }

    private static func drawCup() {
        NSColor.black.setFill()
        cupPath().fill()
    }

    private static func drawSteam() {
        NSColor.black.setStroke()
        steamPath().stroke()
    }

    /// Three S-shaped wisps rising from the bowl, in the space above the rim. Kept inside the
    /// canvas (round caps included) so the status item doesn't change size when it steams.
    static func steamPath() -> NSBezierPath {
        let width: CGFloat = 1
        let bottom = cupTop + 1.5
        let top = size.height - width / 2 - 0.1
        let sway: CGFloat = 1.1 // control-point offset; the wisp itself bends about half this
        // Centred on half-points so a 1pt stroke fills whole pixels at 1x (non-Retina displays).
        let middle = bowlCentre.rounded(.down) + 0.5
        let path = NSBezierPath()
        path.lineWidth = width
        path.lineCapStyle = .round
        // The middle wisp a little taller than the outer two.
        for (dx, drop): (CGFloat, CGFloat) in [(-3, 0.9), (0, 0), (3, 0.9)] {
            let x = middle + dx
            let end = top - drop
            let h = end - bottom
            path.move(to: NSPoint(x: x, y: bottom))
            path.curve(to: NSPoint(x: x, y: end),
                       controlPoint1: NSPoint(x: x + sway, y: bottom + h * 0.4),
                       controlPoint2: NSPoint(x: x - sway, y: bottom + h * 0.6))
        }
        return path
    }

    /// The cup outline as one path: bowl, handle and the hole in the handle. Also the source of
    /// the app icon's cup layer (see Resources/AppIcon.icon).
    static func cupPath() -> NSBezierPath {
        let h = cupTop - cupBottom

        // Bowl: flat top with a small rounded outer corner, near-straight sides, round bottom.
        let rx = (cupRight - bowlLeft) / 2
        let straight = h * 0.12 // depth before the sides start curving in
        let ry = h - straight
        let k: CGFloat = 0.5523
        let corner: CGFloat = 1
        let bowl = NSBezierPath()
        bowl.move(to: NSPoint(x: bowlLeft, y: cupTop))
        bowl.line(to: NSPoint(x: cupRight - corner, y: cupTop))
        bowl.curve(to: NSPoint(x: cupRight, y: cupTop - corner),
                   controlPoint1: NSPoint(x: cupRight - corner * 0.45, y: cupTop),
                   controlPoint2: NSPoint(x: cupRight, y: cupTop - corner * 0.45))
        bowl.line(to: NSPoint(x: cupRight, y: cupTop - straight))
        bowl.curve(to: NSPoint(x: bowlCentre, y: cupBottom),
                   controlPoint1: NSPoint(x: cupRight, y: cupTop - straight - ry * k),
                   controlPoint2: NSPoint(x: bowlCentre + rx * k, y: cupBottom))
        bowl.curve(to: NSPoint(x: bowlLeft, y: cupTop - straight),
                   controlPoint1: NSPoint(x: bowlCentre - rx * k, y: cupBottom),
                   controlPoint2: NSPoint(x: bowlLeft, y: cupTop - straight - ry * k))
        bowl.close()

        // Handle: a loop on the left, square-ish top, rounded bottom-left, joined into the bowl.
        let w = cupRight - cupLeft
        let handle = NSRect(x: cupLeft, y: cupTop - h * 0.58, width: (bowlLeft - cupLeft) + rx * 0.5, height: h * 0.58)
        // One path, not separate fills, so the shared top edge isn't anti-aliased twice (a faint
        // seam at large sizes). Under the non-zero winding rule the handle runs the same way round
        // as the bowl (hence `reversed`) so their overlap stays filled, and the hole runs the
        // opposite way so it's cut out.
        let path = bowl
        path.append(NSBezierPath(roundedRect: handle, corners: (tl: 0.8, bl: h * 0.26)).reversed)
        let hole = NSRect(x: cupLeft + w * 0.115, y: cupTop - h * 0.44,
                          width: w * 0.11, height: h * 0.26)
        path.append(NSBezierPath(roundedRect: hole, corners: (tl: 0.2, bl: hole.width * 0.7)))
        return path
    }
}

private extension NSBezierPath {
    /// Rect with independent top-left / bottom-left radii (right corners square).
    convenience init(roundedRect r: NSRect, corners: (tl: CGFloat, bl: CGFloat)) {
        self.init()
        move(to: NSPoint(x: r.maxX, y: r.maxY))
        line(to: NSPoint(x: r.minX + corners.tl, y: r.maxY))
        appendArc(withCenter: NSPoint(x: r.minX + corners.tl, y: r.maxY - corners.tl), radius: corners.tl,
                  startAngle: 90, endAngle: 180)
        line(to: NSPoint(x: r.minX, y: r.minY + corners.bl))
        appendArc(withCenter: NSPoint(x: r.minX + corners.bl, y: r.minY + corners.bl), radius: corners.bl,
                  startAngle: 180, endAngle: 270)
        line(to: NSPoint(x: r.maxX, y: r.minY))
        close()
    }
}
