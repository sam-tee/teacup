import AppKit

// Test 3: native fullscreen. Watches an app's windows through AX observers (created,
// destroyed, focus, move/resize, minimise) and Space changes, logging each window's
// CGWindowID and AXFullScreen. `raise` brings a window forward via AX and/or activation, to
// see whether macOS then slides to that window's fullscreen Space.

/// Windows seen so far, by element. A destroyed element can no longer report its ID, so the ID
/// is remembered from when it was seen alive.
nonisolated(unsafe) private var known: [(element: AXUIElement, id: CGWindowID?)] = []
nonisolated(unsafe) private var observer: AXObserver?
nonisolated(unsafe) private var watchedApp: NSRunningApplication?

private let windowNotifications = [
    kAXUIElementDestroyedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification,
    kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
]
private let appNotifications = [
    kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
    kAXApplicationActivatedNotification, kAXApplicationDeactivatedNotification,
    kAXApplicationHiddenNotification, kAXApplicationShownNotification,
]

private func knownID(_ e: AXUIElement) -> CGWindowID? {
    known.first { CFEqual($0.element, e) }?.id
}

private func track(_ w: AXUIElement) {
    guard knownID(w) == nil, !known.contains(where: { CFEqual($0.element, w) }) else { return }
    known.append((w, windowID(w)))
    guard let observer else { return }
    for n in windowNotifications {
        let err = AXObserverAddNotification(observer, w, n as CFString, nil)
        if err != .success && err != .notificationAlreadyRegistered {
            say("  (could not watch \(n) on id=\(windowID(w).map(String.init) ?? "?"): err=\(err.rawValue))")
        }
    }
}

private let observerCallback: AXObserverCallback = { _, element, notification, _ in
    let n = notification as String
    switch n {
    case kAXUIElementDestroyedNotification:
        let id = knownID(element)
        known.removeAll { CFEqual($0.element, element) }
        say("\(n) id=\(id.map(String.init) ?? "?")")
    case kAXWindowCreatedNotification:
        track(element)
        say("\(n) \(describe(element))")
    case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
        if string(element, kAXRoleAttribute) == kAXWindowRole { track(element) }
        say("\(n) \(describe(element))")
    case kAXApplicationActivatedNotification, kAXApplicationDeactivatedNotification,
         kAXApplicationHiddenNotification, kAXApplicationShownNotification:
        say(n)
    default:
        say("\(n) \(describe(element))")
    }
}

private func listKnown() {
    guard let app = watchedApp else { return }
    for w in elements(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) { track(w) }
    say("windows (AXWindows plus any seen earlier): \(known.count)")
    for (w, id) in known {
        say("  \(describe(w))\(windowID(w) == nil ? " (remembered id=\(id.map(String.init) ?? "?"))" : "")")
    }
}

/// Brings a window forward. `ax`: AXRaise + AXMain + the app's AXFrontmost. `nsapp`: AXRaise +
/// NSRunningApplication.activate(). `both` (default): all of them. Each step's result is
/// logged, since which one actually moves the Space is the question.
private func raise(_ w: AXUIElement, app: NSRunningApplication, method: String) {
    say("raising id=\(windowID(w).map(String.init) ?? "?") via \(method)")
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    say("  AXRaise err=\(AXUIElementPerformAction(w, kAXRaiseAction as CFString).rawValue)")
    if method == "ax" || method == "both" {
        say("  AXMain=true err=\(AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue).rawValue)")
        say("  app AXFrontmost=true err=\(AXUIElementSetAttributeValue(ax, kAXFrontmostAttribute as CFString, kCFBooleanTrue).rawValue)")
    }
    if method == "nsapp" || method == "both" {
        say("  NSRunningApplication.activate() -> \(app.activate())")
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        say("  1 s later: frontmost=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") \(describe(w))")
    }
}

private func windowByID(_ id: CGWindowID, app: NSRunningApplication) -> AXUIElement? {
    for w in elements(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) { track(w) }
    return known.first { $0.id == id }?.element
}

func runFullscreen(_ argv: [String]) {
    var args = argv
    let usage = """
    usage: spike fullscreen watch APP        log window and Space events; type commands on stdin:
                                               list | raise ID [ax|nsapp|both] | quit
           spike fullscreen list APP         list the app's windows once
           spike fullscreen raise APP ID [--method ax|nsapp|both] [--delay S]
    """
    guard args.count >= 2 else { fail(usage) }
    let cmd = args.removeFirst()
    let app = requireApp(args.removeFirst())
    watchedApp = app
    reportTrust()

    switch cmd {
    case "list":
        listKnown()
    case "raise":
        let method = option(&args, "--method") ?? "both"
        let delay = option(&args, "--delay").flatMap(Double.init) ?? 0
        exitAfter(&args)
        guard let s = args.first, let id = CGWindowID(s) else { fail(usage) }
        // Find the element now, while it's visible: AX may not list a window on another Space.
        guard let w = windowByID(id, app: app) else { fail("no AX window with id \(id)") }
        say("found \(describe(w))")
        if delay > 0 { say("raising in \(delay) s: switch to the Space you want to test from now") }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            raise(w, app: app, method: method)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { exit(0) }
        }
        CFRunLoopRun()
    case "watch":
        exitAfter(&args)
        var obs: AXObserver?
        let err = AXObserverCreate(app.processIdentifier, observerCallback, &obs)
        guard err == .success, let obs else { fail("AXObserverCreate failed: err=\(err.rawValue)") }
        observer = obs
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        for n in appNotifications {
            let e = AXObserverAddNotification(obs, ax, n as CFString, nil)
            if e != .success { say("could not watch \(n): err=\(e.rawValue)") }
        }
        listKnown()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { _ in
            say("ACTIVE SPACE CHANGED; frontmost=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
        }
        // Commands on stdin, read off the main thread and run on it.
        Thread.detachNewThread {
            while let line = readLine() {
                let words = line.split(separator: " ").map(String.init)
                DispatchQueue.main.async {
                    switch words.first {
                    case "list": listKnown()
                    case "raise":
                        guard words.count >= 2, let id = CGWindowID(words[1]),
                              let w = known.first(where: { $0.id == id })?.element ?? windowByID(id, app: app)
                        else { return say("raise: unknown window id (try list)") }
                        raise(w, app: app, method: words.count > 2 ? words[2] : "both")
                    case "quit": exit(0)
                    case nil: break
                    default: say("commands: list | raise ID [ax|nsapp|both] | quit")
                    }
                }
            }
        }
        say("watching \(app.localizedName ?? "?"); Ctrl-C to stop")
        CFRunLoopRun()
    default:
        fail(usage)
    }
}
