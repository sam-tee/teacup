import AppKit
import CoreGraphics
import TeaWMCore

/// The window server's view, from the public `CGWindowListCopyWindowInfo`. It sees what AX
/// doesn't: background tabs (spike 4), windows on other Spaces, and what is really in front.
/// Each call costs a millisecond or two, so they're made on demand, never per mouse move.
enum WindowServer {
    /// Every window ID that exists, on any Space. Background tabs die without an AX
    /// notification (wm-core 8.6); this is how their deaths are noticed.
    static func liveWindowIDs() -> Set<WindowID> {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return Set(list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }

    /// Windows shown on the current Space, wherever they are: parked windows count, since
    /// they're only moved off-screen. Background tabs, minimised windows and hidden apps'
    /// windows don't.
    static func shownWindowIDs() -> Set<WindowID> {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return Set(list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }

    /// The front-most on-screen window under a point (global top-left coordinates). Menus, the
    /// revealed menu bar, the Dock, Spotlight and notification banners are all windows here,
    /// which is the point: hover focus mustn't fire through them.
    ///
    /// Ignored, because they're always there or cover everything without taking the mouse:
    ///  * the pointer itself, a window at cursor level right at the point;
    ///  * fully transparent windows;
    ///  * above-normal windows the size of a whole display. Notification Center shows its
    ///    banners in one (layer 21, 1680×1050 in the live test), which blocked hover and
    ///    clicks everywhere while a banner was up;
    ///  * `ignoring`: teacup's own overlays that take no clicks (the swipe preview). Not
    ///    every window of teacup's: its menus and the clipboard popup must still block hover.
    static func topWindow(at p: Point, displays: [Rect], ignoring: Set<WindowID> = []) -> (id: WindowID, pid: pid_t)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        for w in list {
            if !ignoring.isEmpty, let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value, ignoring.contains(id) { continue }
            // The pointer itself is a window, always right at the point asked about.
            if let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue, layer >= cursorLevel { continue }
            if let alpha = (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0.01 { continue }
            guard let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b),
                  r.contains(CGPoint(x: p.x, y: p.y)),
                  let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            else { continue }
            let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let frame = Rect(x: Double(r.minX), y: Double(r.minY), width: Double(r.width), height: Double(r.height))
            if layer > 0, displays.contains(where: { frame.contains($0, tolerance: 1) }) { continue }
            return (id, pid)
        }
        return nil
    }

    private static let cursorLevel = Int(CGWindowLevelForKey(.cursorWindow))
}

/// Displays as the core wants them: AX coordinates (top-left of the primary display, y down).
@MainActor
enum Screens {
    static func current() -> [Screen] {
        // screens[0] is the primary display, whose bottom-left is AppKit's origin; NSScreen.main
        // is merely the one with the key window, which is the wrong one to flip against.
        guard let primary = NSScreen.screens.first else { return [] }
        let h = primary.frame.height
        func flip(_ r: NSRect) -> Rect {
            Rect(x: Double(r.minX), y: Double(h - r.maxY), width: Double(r.width), height: Double(r.height))
        }
        return NSScreen.screens.map { s in
            let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            return Screen(id: id, frame: flip(s.frame), visibleFrame: flip(s.visibleFrame), uuid: uuid(id),
                          name: s.localizedName, isBuiltIn: CGDisplayIsBuiltin(id) != 0)
        }
    }

    /// The display's UUID, which stays the same across reconnects and reboots while its ID may
    /// not (design 4.6): how workspaces find their way back, and what `[wm.pins]` names.
    static func uuid(_ id: CGDirectDisplayID) -> String? {
        guard let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, u) as String?
    }
}
