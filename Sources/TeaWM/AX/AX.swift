import AppKit
import ApplicationServices
import TeaWMCore

// Thin wrappers over the AX C API. Every call here may block for up to the messaging timeout,
// so they are only ever made on an app's own worker thread (AppWorker), never on main.

enum AX {
    /// How long one AX call may wait for an app (design 2.3). A hung app then costs its own
    /// thread a quarter of a second per call and nobody else anything.
    static let messagingTimeout: Float = 0.25

    static let enhancedUserInterface = "AXEnhancedUserInterface"
    static let fullScreen = "AXFullScreen"

    static func copy(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    static func string(_ e: AXUIElement, _ name: String) -> String? { copy(e, name) as? String }

    static func bool(_ e: AXUIElement, _ name: String) -> Bool? { (copy(e, name) as? NSNumber)?.boolValue }

    static func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = copy(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func elements(_ e: AXUIElement, _ name: String) -> [AXUIElement]? {
        guard let v = copy(e, name), CFGetTypeID(v) == CFArrayGetTypeID() else { return nil }
        return (v as! [AnyObject]).compactMap { item in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? (item as! AXUIElement) : nil
        }
    }

    static func position(_ e: AXUIElement) -> CGPoint? {
        guard let v = copy(e, kAXPositionAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    static func size(_ e: AXUIElement) -> CGSize? {
        guard let v = copy(e, kAXSizeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    static func frame(_ e: AXUIElement) -> Rect? {
        guard let p = position(e), let s = size(e) else { return nil }
        return Rect(x: Double(p.x), y: Double(p.y), width: Double(s.width), height: Double(s.height))
    }

    @discardableResult
    static func set(_ e: AXUIElement, _ name: String, _ value: Bool) -> AXError {
        AXUIElementSetAttributeValue(e, name as CFString, value ? kCFBooleanTrue : kCFBooleanFalse)
    }

    @discardableResult
    static func setPosition(_ e: AXUIElement, _ p: CGPoint) -> AXError {
        var p = p
        guard let v = AXValueCreate(.cgPoint, &p) else { return .failure }
        return AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, v)
    }

    @discardableResult
    static func setSize(_ e: AXUIElement, _ s: CGSize) -> AXError {
        var s = s
        guard let v = AXValueCreate(.cgSize, &s) else { return .failure }
        return AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, v)
    }

    static func isSettable(_ e: AXUIElement, _ name: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(e, name as CFString, &settable) == .success && settable.boolValue
    }

    /// Everything the core wants to know about a window (`WindowFacts`), or nil if it isn't a
    /// window or has no ID. `appHidden` folds ⌘H into "minimised", as the core expects.
    static func facts(_ w: AXUIElement, id: WindowID, pid: pid_t, bundleID: String?, appHidden: Bool) -> WindowFacts? {
        guard string(w, kAXRoleAttribute) == kAXWindowRole else { return nil }
        let subrole = string(w, kAXSubroleAttribute) ?? "AXUnknown"
        // Fixed-size windows float (design 3.6). No zoom button, or a size that can't be set,
        // marks them. Min size equal to max size isn't readable through AX; such windows
        // normally also lack a zoom button.
        let resizable = isSettable(w, kAXSizeAttribute) && element(w, kAXZoomButtonAttribute) != nil
        return WindowFacts(
            id: id, pid: pid, bundleID: bundleID,
            title: string(w, kAXTitleAttribute) ?? "",
            subrole: subrole,
            isResizable: resizable,
            frame: frame(w) ?? Rect(x: 0, y: 0, width: 0, height: 0),
            isMinimised: appHidden || (bool(w, kAXMinimizedAttribute) ?? false),
            isFullscreen: bool(w, fullScreen) ?? false
        )
    }
}

/// An AX element as a dictionary key, by CFEqual and CFHash: the destroyed notification hands
/// back an element that can no longer report its window ID, so the ID is looked up by element.
struct AXKey: Hashable {
    let element: AXUIElement

    static func == (a: AXKey, b: AXKey) -> Bool { CFEqual(a.element, b.element) }
    func hash(into h: inout Hasher) { h.combine(CFHash(element)) }
}
