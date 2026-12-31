import AppKit
import ApplicationServices
import os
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
        return checked(e) { AXUIElementCopyAttributeValue(e, name as CFString, &v) } == .success ? v : nil
    }

    /// Makes an AX call, and counts it for `status` if it timed out: failed with
    /// `cannotComplete` after waiting most of the timeout. An app that is launching or has
    /// quit fails the same way but at once, and isn't counted.
    @discardableResult
    static func checked(_ e: AXUIElement, _ call: () -> AXError) -> AXError {
        let start = DispatchTime.now().uptimeNanoseconds
        let err = call()
        if err == .cannotComplete,
           Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 >= Double(messagingTimeout) * 0.8
        {
            AXTimeouts.record(e)
        }
        return err
    }

    @discardableResult
    static func perform(_ e: AXUIElement, _ action: String) -> AXError {
        checked(e) { AXUIElementPerformAction(e, action as CFString) }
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
        checked(e) { AXUIElementSetAttributeValue(e, name as CFString, value ? kCFBooleanTrue : kCFBooleanFalse) }
    }

    @discardableResult
    static func setPosition(_ e: AXUIElement, _ p: CGPoint) -> AXError {
        var p = p
        guard let v = AXValueCreate(.cgPoint, &p) else { return .failure }
        return checked(e) { AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, v) }
    }

    @discardableResult
    static func setSize(_ e: AXUIElement, _ s: CGSize) -> AXError {
        var s = s
        guard let v = AXValueCreate(.cgSize, &s) else { return .failure }
        return checked(e) { AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, v) }
    }

    static func isSettable(_ e: AXUIElement, _ name: String) -> Bool {
        var settable: DarwinBoolean = false
        return checked(e) { AXUIElementIsAttributeSettable(e, name as CFString, &settable) } == .success && settable.boolValue
    }

    struct TimedOut: Error {}

    /// Everything the core wants to know about a window (`WindowFacts`), or nil if it isn't a
    /// window or has no ID. `appHidden` folds ⌘H into "minimised", as the core expects. Throws
    /// if the app didn't answer in time: a missing answer isn't a fact about the window.
    static func facts(_ w: AXUIElement, id: WindowID, pid: pid_t, bundleID: String?, appHidden: Bool) throws -> WindowFacts? {
        /// `body`'s answer, unless one of its calls hit the messaging timeout.
        func read<T>(_ body: () -> T) throws -> T {
            let before = AXTimeouts.count(pid)
            let value = body()
            if AXTimeouts.count(pid) != before { throw TimedOut() }
            return value
        }
        guard try read({ string(w, kAXRoleAttribute) }) == kAXWindowRole else { return nil }
        let subrole = try read { string(w, kAXSubroleAttribute) } ?? "AXUnknown"
        // Fixed-size windows float (design 3.6). No zoom button, or a size that can't be set,
        // marks them. Min size equal to max size isn't readable through AX; such windows
        // normally also lack a zoom button.
        let resizable = try read { isSettable(w, kAXSizeAttribute) && element(w, kAXZoomButtonAttribute) != nil }
        return try WindowFacts(
            id: id, pid: pid, bundleID: bundleID,
            title: read { string(w, kAXTitleAttribute) } ?? "",
            subrole: subrole,
            isResizable: resizable,
            frame: read { frame(w) } ?? Rect(x: 0, y: 0, width: 0, height: 0),
            isMinimised: appHidden || (read { bool(w, kAXMinimizedAttribute) } ?? false),
            isFullscreen: read { bool(w, fullScreen) } ?? false
        )
    }
}

/// AX calls that hit the messaging timeout, by app, for `status`.
/// Every app's worker thread writes here, so it's behind a lock; only timeouts take it.
enum AXTimeouts {
    private static let counts = OSAllocatedUnfairLock(initialState: [pid_t: Int]())

    static func record(_ e: AXUIElement) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(e, &pid) == .success else { return }
        let app = pid
        let n = counts.withLock { c -> Int in
            c[app, default: 0] += 1
            return c[app]!
        }
        // Rare, and the log's timestamps say whether they cluster around wake, display changes
        // or one app's own operations.
        let name = NSRunningApplication(processIdentifier: app)?.localizedName ?? "pid \(app)"
        AppWorker.log.notice("AX timeout: \(name, privacy: .public) (\(n) so far)")
    }

    static func count(_ pid: pid_t) -> Int { counts.withLock { $0[pid] ?? 0 } }

    static var byPid: [pid_t: Int] { counts.withLock { $0 } }
}

/// An AX element as a dictionary key, by CFEqual and CFHash: the destroyed notification hands
/// back an element that can no longer report its window ID, so the ID is looked up by element.
struct AXKey: Hashable {
    let element: AXUIElement

    static func == (a: AXKey, b: AXKey) -> Bool { CFEqual(a.element, b.element) }
    func hash(into h: inout Hasher) { h.combine(CFHash(element)) }
}
