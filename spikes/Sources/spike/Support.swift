import AppKit
import ApplicationServices

// Shared helpers for the spikes: AX attribute access, app lookup, logging, option parsing.

/// Private: AX element → CGWindowID. Every macOS WM uses it (design 2.5).
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

func windowID(_ e: AXUIElement) -> CGWindowID? {
    var id: CGWindowID = 0
    return _AXUIElementGetWindow(e, &id) == .success ? id : nil
}

func rawAttr(_ e: AXUIElement, _ name: String) -> (CFTypeRef?, AXError) {
    var v: CFTypeRef?
    let err = AXUIElementCopyAttributeValue(e, name as CFString, &v)
    return (v, err)
}

func string(_ e: AXUIElement, _ name: String) -> String? { rawAttr(e, name).0 as? String }

func bool(_ e: AXUIElement, _ name: String) -> Bool? { (rawAttr(e, name).0 as? NSNumber)?.boolValue }

func elements(_ e: AXUIElement, _ name: String) -> [AXUIElement] {
    guard let v = rawAttr(e, name).0, CFGetTypeID(v) == CFArrayGetTypeID() else { return [] }
    return (v as! [AnyObject]).compactMap { item in
        CFGetTypeID(item) == AXUIElementGetTypeID() ? (item as! AXUIElement) : nil
    }
}

func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
    guard let v = rawAttr(e, name).0, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
}

func point(_ e: AXUIElement) -> CGPoint? {
    guard let v = rawAttr(e, kAXPositionAttribute).0, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
    var p = CGPoint.zero
    return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
}

func size(_ e: AXUIElement) -> CGSize? {
    guard let v = rawAttr(e, kAXSizeAttribute).0, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
    var s = CGSize.zero
    return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
}

@discardableResult
func setPosition(_ e: AXUIElement, _ p: CGPoint) -> AXError {
    var p = p
    return AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
}

func fmt(_ p: CGPoint?) -> String { p.map { "\(Int($0.x)),\(Int($0.y))" } ?? "?" }
func fmt(_ s: CGSize?) -> String { s.map { "\(Int($0.width))x\(Int($0.height))" } ?? "?" }
func fmt(_ r: CGRect) -> String { "\(fmt(r.origin)) \(fmt(r.size))" }
func yn(_ b: Bool?) -> String { b.map { $0 ? "yes" : "no" } ?? "?" }

/// One line per window: everything the tests ask about.
func describe(_ w: AXUIElement) -> String {
    let id = windowID(w).map(String.init) ?? "?"
    let title = string(w, kAXTitleAttribute) ?? ""
    return "id=\(id) role=\(string(w, kAXRoleAttribute) ?? "?") subrole=\(string(w, kAXSubroleAttribute) ?? "?") "
        + "pos=\(fmt(point(w))) size=\(fmt(size(w))) fullscreen=\(yn(bool(w, "AXFullScreen"))) "
        + "minimised=\(yn(bool(w, kAXMinimizedAttribute))) main=\(yn(bool(w, kAXMainAttribute))) "
        + "focused=\(yn(bool(w, kAXFocusedAttribute))) onscreen=\(yn(windowID(w).flatMap(isOnScreen))) title=\(title.debugDescription)"
}

/// Whether the window server shows the window on the current Space.
func isOnScreen(_ id: CGWindowID) -> Bool? {
    guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
          let first = info.first else { return nil }
    return (first[kCGWindowIsOnscreen as String] as? Bool) ?? false
}

/// By pid, bundle ID or (case-insensitive) name.
func findApp(_ query: String) -> NSRunningApplication? {
    if let pid = Int32(query) { return NSRunningApplication(processIdentifier: pid) }
    let apps = NSWorkspace.shared.runningApplications
    return apps.first { $0.bundleIdentifier == query }
        ?? apps.first { $0.localizedName?.caseInsensitiveCompare(query) == .orderedSame }
        ?? apps.first { $0.localizedName?.lowercased().hasPrefix(query.lowercased()) == true }
}

func requireApp(_ query: String?) -> NSRunningApplication {
    guard let query else { fail("missing APP (a name, bundle ID or pid)") }
    guard let app = findApp(query) else { fail("no running app matches '\(query)'") }
    say("app: \(app.localizedName ?? "?") \(app.bundleIdentifier ?? "?") pid=\(app.processIdentifier)")
    return app
}

/// The app's focused window, else its main window, else its first window.
func frontWindow(of app: NSRunningApplication) -> AXUIElement? {
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    return element(ax, kAXFocusedWindowAttribute) ?? element(ax, kAXMainWindowAttribute) ?? elements(ax, kAXWindowsAttribute).first
}

/// Run unsigned from a terminal, a process is charged to the terminal app, so it's the
/// terminal's Accessibility grant that counts.
func reportTrust() {
    let trusted = AXIsProcessTrusted()
    say("accessibility: \(trusted ? "trusted" : "NOT trusted")"
        + (trusted ? "" : " (grant it to the terminal app this runs in, under Privacy & Security › Accessibility)"))
}

private let started = Date()

func say(_ s: String) {
    let t = String(format: "%8.3f", Date().timeIntervalSince(started))
    print("[\(t)] \(s)")
    fflush(stdout)
}

func fail(_ s: String) -> Never {
    FileHandle.standardError.write(Data("spike: \(s)\n".utf8))
    exit(1)
}

/// `--name value` from argv, removing both.
func option(_ args: inout [String], _ name: String) -> String? {
    guard let i = args.firstIndex(of: name) else { return nil }
    guard i + 1 < args.count else { fail("\(name) needs a value") }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}

func flag(_ args: inout [String], _ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}

/// Stops the run loop after `--seconds N`, so a spike can run unattended.
func exitAfter(_ args: inout [String]) {
    guard let s = option(&args, "--seconds") else { return }
    guard let n = Double(s) else { fail("--seconds expects a number") }
    DispatchQueue.main.asyncAfter(deadline: .now() + n) {
        say("--seconds \(s) elapsed; exiting")
        exit(0)
    }
}

/// Adds an event tap to the main run loop. `.defaultTap` (active, passing events on) is what
/// teacup's real input tap will be; it needs Accessibility, and `tapCreate` returns nil
/// without it.
func installTap(mask: CGEventMask, callback: CGEventTapCallBack) -> CFMachPort {
    guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                      eventsOfInterest: mask, callback: callback, userInfo: nil)
    else {
        fail("CGEvent.tapCreate failed: no Accessibility permission for this process (or its terminal)")
    }
    let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    return tap
}

/// The tap that `tapDisabledByTimeout` should re-enable. C callbacks can't capture.
nonisolated(unsafe) var activeTap: CFMachPort?

func handleTapDisabled(_ type: CGEventType) -> Bool {
    guard type == .tapDisabledByTimeout || type == .tapDisabledByUserInput else { return false }
    say("tap disabled by \(type == .tapDisabledByTimeout ? "timeout" : "user input"); re-enabling")
    if let activeTap { CGEvent.tapEnable(tap: activeTap, enable: true) }
    return true
}

func modifierString(_ f: CGEventFlags) -> String {
    var s = ""
    if f.contains(.maskControl) { s += "⌃" }
    if f.contains(.maskAlternate) { s += "⌥" }
    if f.contains(.maskShift) { s += "⇧" }
    if f.contains(.maskCommand) { s += "⌘" }
    if f.contains(.maskSecondaryFn) { s += "fn" }
    if f.contains(.maskAlphaShift) { s += "⇪" }
    return s.isEmpty ? "-" : s
}
