import AppKit

// Test 4: what AX (and the window server) report for a window with native tabs, e.g. a
// Finder window with several tabs. Read-only.

/// Depth-first search for elements with `role`, a few levels down.
private func find(role: String, in e: AXUIElement, depth: Int) -> [AXUIElement] {
    guard depth > 0 else { return [] }
    var found: [AXUIElement] = []
    for child in elements(e, kAXChildrenAttribute) {
        if string(child, kAXRoleAttribute) == role { found.append(child) }
        found += find(role: role, in: child, depth: depth - 1)
    }
    return found
}

func runTabs(_ argv: [String]) {
    var args = argv
    guard !args.isEmpty else { fail("usage: spike tabs APP") }
    let app = requireApp(args.removeFirst())
    reportTrust()
    dumpAXWindows(app)
    dumpWindowServer(app)
}

func dumpAXWindows(_ app: NSRunningApplication) {
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    let (_, err) = rawAttr(ax, kAXWindowsAttribute)
    let windows = elements(ax, kAXWindowsAttribute)
    say("AX windows: \(windows.count) (AXWindows err=\(err.rawValue))")
    for w in windows {
        say("  \(describe(w))")
        for group in find(role: kAXTabGroupRole, in: w, depth: 4) {
            let tabs = elements(group, kAXTabsAttribute)
            let buttons = tabs.isEmpty ? elements(group, kAXChildrenAttribute) : tabs
            say("    tab group: \(buttons.count) tabs")
            for t in buttons {
                let selected = (rawAttr(t, kAXValueAttribute).0 as? NSNumber)?.boolValue
                say("      role=\(string(t, kAXRoleAttribute) ?? "?") title=\((string(t, kAXTitleAttribute) ?? "").debugDescription) "
                    + "selected=\(yn(selected)) own-window-id=\(windowID(t).map(String.init) ?? "-")")
            }
        }
    }
    if let focused = element(ax, kAXFocusedWindowAttribute) { say("focused window id=\(windowID(focused).map(String.init) ?? "?")") }
}

/// The window server's view, which also lists windows AX doesn't (hidden tabs, other Spaces).
/// Window titles need Screen Recording; without it the name is missing.
func dumpWindowServer(_ app: NSRunningApplication) {
    guard let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
        say("CGWindowListCopyWindowInfo failed")
        return
    }
    let mine = all.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier }
    say("window server windows for pid \(app.processIdentifier): \(mine.count)")
    for w in mine {
        let id = w[kCGWindowNumber as String] as? Int ?? -1
        let layer = w[kCGWindowLayer as String] as? Int ?? -1
        let onscreen = w[kCGWindowIsOnscreen as String] as? Bool ?? false
        let alpha = w[kCGWindowAlpha as String] as? Double ?? -1
        let name = w[kCGWindowName as String] as? String
        var bounds = "?"
        if let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) { bounds = fmt(r) }
        say("  id=\(id) layer=\(layer) onscreen=\(onscreen) alpha=\(alpha) bounds=\(bounds) name=\(name.map { $0.debugDescription } ?? "(hidden: no Screen Recording)")")
    }
}
