import AppKit
import ApplicationServices
import TeaKit
import TeaWMCore

/// The window manager's macOS layer (design 2.3): config, key bindings, gestures, the menu
/// section, the `wm` CLI and the checks around running at all. `WMHost` does the window work.
///
/// The WM runs only when all of these hold, and one place (`reconcile`) starts and stops it:
///  * `[wm] enabled` in the config;
///  * the menu's switch is on (runtime only, never written to the config);
///  * no other window manager is running (Paneru, AeroSpace, yabai, Amethyst);
///  * Accessibility is granted (polled, never prompted for).
@MainActor
public final class WMModule: NSObject, TeaModule {
    public let id = ModuleID.wm
    public let displayName = "Window manager"

    private var host: TeaHost?
    private var wm: WMHost?
    private var settings = WMSettings()
    private var started = false
    private var switchedOff = false
    private var otherWMs: [String] = []
    private var gestures = GestureMapper()
    /// Where a swipe will land, while the fingers move (`[wm.swipe] preview`).
    private lazy var preview = SwipePreview { [weak self] in
        guard let self else { return true }
        return self.gestures.swipeProgress(at: WMHost.now()) == nil
    }
    /// Swipes recognised and what they ran, for `status`.
    private var swipeCount = 0
    private var lastSwipe: String?
    private var pollTimer: Timer?
    /// The slow re-check of the warnings (design 4.10).
    private var checkTimer: Timer?
    static let checkInterval: TimeInterval = 5
    private var observers: [NSObjectProtocol] = []
    /// Whether the last binding table had the WM's keys in it.
    private var bindingsRegistered = false
    private var statusTitle: String?

    public override init() {}

    public var configSections: [ConfigSection] { [WMSettings.section] }

    public var commands: [ModuleCommand] {
        [ModuleCommand(name: "wm", summary: "window manager: commands (focus left, workspace 3…), windows, workspaces, displays, state, rescue") { [weak self] args in
            guard let self else { return .fail("wm: shutting down") }
            return self.cli(args)
        }]
    }

    /// The WM's keys are bound only while it may run, so with it off they reach other apps.
    private var wantsBindings: Bool { settings.enabled && !switchedOff && otherWMs.isEmpty }

    // MARK: Config

    public func apply(_ config: TeaConfig, bindings: inout BindingRegistrar) {
        let new = config.section("wm", as: WMSettings.self) ?? WMSettings()
        let changed = new != settings
        settings = new
        // A reload mid-swipe resets the recogniser below; the preview goes with it.
        if changed { preview.hide(animated: false) }
        bindingsRegistered = wantsBindings
        if bindingsRegistered {
            for b in new.bindings {
                let command = b.command
                bindings.register(binding: b.combo, id: b.id, repeats: b.repeats) { [weak self] in
                    self?.wm?.run(command)
                }
            }
        }
        gestures.superModifiers = config.superModifiers
        if changed || gestures.direction != new.swipeDirection || gestures.swipes.fingers != new.swipeFingers {
            gestures = GestureMapper(fingers: new.swipeFingers, direction: new.swipeDirection, superModifiers: config.superModifiers)
        }
        // Not from inside apply: reconcile may rebuild the bindings, which calls apply.
        if started {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // A reload is a natural moment to look again: you may have just fixed one.
                    self.checkSystem()
                    if changed { self.wm?.configChanged(self.settings.core) }
                    self.subscribeInput()
                }
            }
        }
    }

    // MARK: Lifecycle

    public func start(host: TeaHost) {
        self.host = host
        started = true
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.preview.hide(animated: false)
                self?.checkSystem()
            }
        })
        // An app WM (AeroSpace, Amethyst) that quits frees us to start.
        observers.append(ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.otherWMs.isEmpty else { return }
                self.checkSystem()
            }
        })
        // Settings fixed in System Settings, or a daemon WM (yabai, Paneru) started or quit,
        // which NSWorkspace doesn't announce.
        let t = Timer(timeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkSystem() }
        }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        checkTimer = t
        checkSystem()
    }

    public func stop() {
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers = []
        pollTimer?.invalidate()
        pollTimer = nil
        checkTimer?.invalidate()
        checkTimer = nil
        stopWM()
        started = false
    }

    /// Start-up, wake, reload and periodic checks: macOS settings and other window managers
    /// (design 4.10). Also starts or stops the WM if another one came or went.
    private func checkSystem() {
        guard let host else { return }
        for f in SystemChecks.settings() { host.warnings.set(f.id, source: "wm", f.message) }
        otherWMs = SystemChecks.otherWMs()
        host.warnings.set("other-wm", source: "wm", otherWMs.isEmpty ? nil :
            "\(otherWMs.joined(separator: ", ")) is running, so teacup's window manager stays off until it quits")
        reconcile()
    }

    /// Starts or stops the WM to match its conditions, and keeps the bindings in step.
    private func reconcile() {
        guard started, let host else { return }
        let trusted = AXIsProcessTrusted()
        let run = wantsBindings && trusted
        if run, wm == nil {
            startWM(host)
        } else if !run, wm != nil {
            stopWM()
        }
        // Accessibility can be granted at any time; look every few seconds until it is.
        if wantsBindings, !trusted {
            if pollTimer == nil {
                let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.reconcile() } }
                RunLoop.main.add(t, forMode: .common)
                pollTimer = t
            }
        } else {
            pollTimer?.invalidate()
            pollTimer = nil
        }
        if bindingsRegistered != wantsBindings { host.rebuildBindings() }
        subscribeInput()
        updateStatusTitle()
    }

    private func startWM(_ host: TeaHost) {
        let w = WMHost(config: settings.core, layoutURL: host.stateDirectory.appending(path: "wm-layout.json"))
        w.onChange = { [weak self] in self?.updateStatusTitle() }
        w.ignoredWindows = { [weak self] in self?.preview.windowIDs ?? [] }
        wm = w
        w.start()
    }

    /// Puts every window back on screen, then lets go of them.
    private func stopWM() {
        host?.input.unsubscribe(id: "wm")
        preview.hide(animated: false)
        guard let w = wm else { return }
        wm = nil
        w.stop()
        updateStatusTitle()
    }

    /// Gestures, `super` + scroll and the pointer. Resubscribed whenever `super` or the
    /// finger count changes, since what to swallow is fixed when subscribing.
    private func subscribeInput() {
        guard let host else { return }
        guard wm != nil else {
            host.input.unsubscribe(id: "wm")
            return
        }
        let swallow = SwallowRule(gestureFingers: [settings.swipeFingers], scrollModifiers: [gestures.superModifiers])
        host.input.subscribe(id: "wm", swallow: swallow, pointer: true) { [weak self] sample in
            self?.input(sample)
        }
    }

    private func input(_ sample: InputSample) {
        guard let wm else { return }
        switch sample {
        case .gesture(let g):
            let step = gestures.gesture(g)
            if let c = step {
                swipeCount += 1
                lastSwipe = c.description
                wm.run(c)
            }
            // After the step, so the preview reads its result. Every trackpad frame comes
            // through here; the preview returns at once unless a swipe is under way. Progress
            // is read on the same clock as the preview's hide check, so a late frame of a
            // swipe it has already called over can't bring it back.
            if settings.swipePreview, wm.isSynced {
                let now = WMHost.now()
                preview.follow(gestures.swipeProgress(at: now), stepped: step != nil, gestures: gestures,
                               core: wm.core, time: now)
            }
        case .scroll(let s):
            if let c = gestures.scroll(s) { wm.run(c) }
        case .pointer(let p):
            let point = Point(x: p.x, y: p.y)
            switch p.kind {
            case .moved: wm.pointerMoved(point)
            case .leftDown: wm.pointerClicked(point)
            }
        }
    }

    /// Only on change: this runs after every input, pointer moves included.
    private func updateStatusTitle() {
        let title = wm.map { "\($0.core.currentWorkspace)" }
        guard title != statusTitle else { return }
        statusTitle = title
        host?.setStatusTitle(title)
    }

    // MARK: State, for the menu, status and CLI

    /// Why the WM isn't running, or nil if it is.
    private var offReason: String? {
        if wm != nil { return nil }
        if !settings.enabled { return "off in the config ([wm] enabled = false)" }
        if switchedOff { return "switched off from the menu" }
        if !otherWMs.isEmpty { return "\(otherWMs.joined(separator: ", ")) is running" }
        if !AXIsProcessTrusted() { return "waiting for Accessibility" }
        return "not started"
    }

    private func appName(_ pid: pid_t, _ bundleID: String?) -> String {
        NSRunningApplication(processIdentifier: pid)?.localizedName ?? bundleID ?? "pid \(pid)"
    }

    /// `Built-in Retina Display [1]` (focused) or `LG UltraFine 2`: the display and the
    /// workspace it shows.
    private func displaySummary(_ d: DisplayInfo) -> String {
        let n = d.workspace.map(String.init) ?? "-"
        return "\(displayName(d)) \(d.isFocused ? "[\(n)]" : n)"
    }

    private func displayName(_ d: DisplayInfo) -> String {
        d.name.isEmpty ? "display \(d.id)" : d.name
    }

    private func label(_ w: WindowInfo) -> String {
        let app = appName(w.pid, w.bundleID)
        return w.title.isEmpty ? app : "\(app): \(w.title)"
    }

    public func statusLines() -> [String] {
        guard let wm else { return ["off: \(offReason ?? "?")"] }
        let core = wm.core
        let spaces = core.workspaceList().filter { $0.windowCount > 0 || $0.isCurrent }.map { w in
            w.isCurrent ? "[\(w.number)]" : "\(w.number)"
        }
        var lines = [
            "running: \(core.windowList().count) windows in \(wm.appCount) apps\(wm.isSynced ? "" : " (syncing)")",
            "workspaces: \(spaces.joined(separator: " "))",
            "displays: " + core.displayList().map(displaySummary).joined(separator: "; "),
        ]
        if let f = core.focusedWindow, let w = core.window(f) { lines.append("focused: \(w.id) \(label(w))") }
        let fullscreen = core.windowList().filter(\.isFullscreen)
        if !fullscreen.isEmpty { lines.append("fullscreen: " + fullscreen.map { "\($0.id) \(label($0))" }.joined(separator: ", ")) }
        lines.append("space changes seen: \(wm.spaceChanges)")
        lines.append("swipes: \(swipeCount) recognised" + (lastSwipe.map { ", last \($0)" } ?? "")
            + (settings.swipePreview ? "; preview on, shown \(preview.shownCount) times" : "; preview off"))
        lines += wm.statsLines()
        return lines
    }

    // MARK: Menu

    public func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if let wm {
            let core = wm.core
            var head = "Workspace \(core.currentWorkspace)"
            let displays = core.displayList()
            if displays.count > 1, let d = displays.first(where: \.isFocused) { head += " on \(displayName(d))" }
            if let f = core.focusedWindow, let w = core.window(f) {
                let l = label(w)
                head += " · " + (l.count > 50 ? String(l.prefix(49)) + "…" : l)
            }
            items.append(disabled(head))
            // Native fullscreen windows live on their own Space; listed so they're never lost.
            for w in core.windowList() where w.isFullscreen {
                let mi = item("Fullscreen: \(label(w))", #selector(focusWindow(_:)))
                mi.representedObject = NSNumber(value: w.id)
                items.append(mi)
            }
            items.append(item("Rescue All Windows", #selector(rescueAll)))
        } else {
            items.append(disabled("Off: \(offReason ?? "?")"))
        }
        let toggle = item("Window Manager On", #selector(toggle))
        toggle.state = switchedOff ? .off : .on
        toggle.toolTip = "For this session only; [wm] enabled in the config is what lasts"
        items.append(toggle)
        return items
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: action, keyEquivalent: "")
        mi.target = self
        return mi
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        mi.isEnabled = false
        return mi
    }

    @objc private func focusWindow(_ sender: NSMenuItem) {
        guard let n = sender.representedObject as? NSNumber else { return }
        wm?.run(.focusWindow(n.uint32Value))
    }

    @objc private func rescueAll() { wm?.rescue() }

    @objc private func toggle() {
        switchedOff.toggle()
        // Looks for other window managers again too: yabai and Paneru are daemons, whose
        // quitting NSWorkspace doesn't announce.
        checkSystem()
    }

    // MARK: CLI

    static let usage: String = {
        let queries = [
            "windows [--json]       managed windows",
            "workspaces [--json]    workspaces and their columns",
            "displays [--json]      displays, the workspace each shows, and their UUIDs for [wm.pins]",
            "state --json           everything, including the saved layout",
            "rescue                 bring every window on screen (and keep running)",
            "reapply                send every window its frame again",
        ]
        return "usage: wm COMMAND\n\nqueries:\n" + queries.map { "  " + $0 }.joined(separator: "\n")
            + "\n\ncommands (also for [wm.bindings]):\n" + Command.usage.map { "  " + $0 }.joined(separator: "\n")
    }()

    func cli(_ args: [String]) -> IPCResponse {
        if args.isEmpty || ["help", "-h", "--help"].contains(args[0]) { return .ok(Self.usage) }
        guard let wm else { return .fail("wm: the window manager is off: \(offReason ?? "?")") }
        guard wm.isSynced else { return .fail("wm: still starting up; try again in a moment") }
        let core = wm.core
        let rest = Array(args.dropFirst())
        switch args[0] {
        case "windows":
            if rest == ["--json"] { return .ok(Self.json(core.windowList())) }
            guard rest.isEmpty else { return .fail("usage: wm windows [--json]", code: 2) }
            return .ok(windowsText(core))
        case "workspaces":
            if rest == ["--json"] { return .ok(Self.json(core.workspaceList())) }
            guard rest.isEmpty else { return .fail("usage: wm workspaces [--json]", code: 2) }
            return .ok(workspacesText(core))
        case "displays":
            if rest == ["--json"] { return .ok(Self.json(core.displayList())) }
            guard rest.isEmpty else { return .fail("usage: wm displays [--json]", code: 2) }
            return .ok(displaysText(core))
        case "state":
            guard rest == ["--json"] else { return .fail("usage: wm state --json", code: 2) }
            return .ok(Self.json(WMState(core)))
        case "rescue":
            guard rest.isEmpty else { return .fail("usage: wm rescue", code: 2) }
            wm.rescue()
            return .ok("rescued \(core.rescueFrames().count) windows; the layout comes back on the next change (or `wm reapply`)")
        case "reapply":
            guard rest.isEmpty else { return .fail("usage: wm reapply", code: 2) }
            wm.reapply()
            return .ok()
        default:
            switch Command.parse(words: args) {
            case .success(let c):
                wm.run(c)
                return .ok()
            case .failure(let e):
                return .fail("wm: \(e.message)", code: 2)
            }
        }
    }

    private func windowsText(_ core: WMCore) -> String {
        let list = core.windowList()
        guard !list.isEmpty else { return "no managed windows" }
        var lines = ["ID        WS  LAYOUT    COL  FLAGS  WINDOW"]
        for w in list {
            var flags = ""
            if w.isFocused { flags += "*" }
            if w.isSticky { flags += "s" }
            if w.isMinimised { flags += "m" }
            if w.isFullscreen { flags += "F" }
            if !w.tabs.isEmpty { flags += "t\(w.tabs.count)" }
            let ws = w.workspace.map(String.init) ?? "all"
            let col = w.column.map { c in w.row.map { "\(c).\($0)" } ?? "\(c)" } ?? "-"
            lines.append(pad("\(w.id)", 10) + pad(ws, 4) + pad(w.layout.rawValue, 10) + pad(col, 5) + pad(flags, 7) + label(w))
        }
        lines.append("")
        lines.append("flags: * focused, s sticky, m minimised or hidden, F native fullscreen, tN with N other tabs")
        lines.append("displays: " + core.displayList().map(displaySummary).joined(separator: "; "))
        return lines.joined(separator: "\n")
    }

    private func displaysText(_ core: WMCore) -> String {
        var lines: [String] = []
        for d in core.displayList() {
            var flags: [String] = []
            if d.isFocused { flags.append("focused") }
            if d.isMain { flags.append("main") }
            flags.append(d.isBuiltIn ? "built-in" : "external")
            let size = "\(Int(d.frame.width))×\(Int(d.frame.height)) at \(Int(d.frame.x)),\(Int(d.frame.y))"
            lines.append("\(displayName(d)) (\(flags.joined(separator: ", "))): \(size)")
            lines.append("  shows \(d.workspace.map(String.init) ?? "-"); workspaces \(d.workspaces.map(String.init).joined(separator: " "))"
                + (d.pinned.isEmpty ? "" : "; pinned \(d.pinned.map(String.init).joined(separator: " "))"))
            lines.append("  uuid \(d.uuid ?? "unknown"), id \(d.id)")
        }
        lines.append("")
        lines.append("left to right; focus-display next goes rightwards and wraps")
        return lines.joined(separator: "\n")
    }

    private func workspacesText(_ core: WMCore) -> String {
        let displays = core.displayList()
        let several = displays.count > 1
        let names = Dictionary(displays.map { ($0.id, displayName($0)) }, uniquingKeysWith: { a, _ in a })
        return core.workspaceList().map { w in
            var parts = [w.isCurrent ? "[\(w.number)]" : (w.isPrevious ? "(\(w.number))" : " \(w.number) ")]
            if several { parts.append(w.isVisible ? "on \(names[w.screen] ?? "?")" : "(\(names[w.screen] ?? "?"))") }
            if w.windowCount == 0 { return parts.joined(separator: " ") + " empty" }
            parts.append(w.columns.map { "[" + $0.map(String.init).joined(separator: " ") + "]" }.joined(separator: " "))
            if !w.floating.isEmpty { parts.append("floating " + w.floating.map(String.init).joined(separator: " ")) }
            if !w.minimised.isEmpty { parts.append("minimised " + w.minimised.map(String.init).joined(separator: " ")) }
            if let f = w.focusedWindow { parts.append("focus \(f)") }
            return parts.joined(separator: " ")
        }.joined(separator: "\n") + "\n\n[n] current, (n) previous; columns left to right"
            + (several ? "; \"on\" the display showing it, (in brackets) the one a hidden workspace waits on" : "")
    }

    private func pad(_ s: String, _ n: Int) -> String { s.padding(toLength: max(n, s.count + 1), withPad: " ", startingAt: 0) }

    static func json<T: Encodable>(_ value: T) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? enc.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }
}

/// `wm state --json`: everything worth seeing when debugging.
struct WMState: Encodable {
    var currentWorkspace: Int
    var previousWorkspace: Int?
    var focusedWindow: WindowID?
    var screens: [Screen]
    var displays: [DisplayInfo]
    var windows: [WindowInfo]
    var workspaces: [WorkspaceInfo]
    var targetFrames: [String: Rect]
    var snapshot: WMSnapshot

    init(_ core: WMCore) {
        currentWorkspace = core.currentWorkspace
        previousWorkspace = core.previousWorkspace
        focusedWindow = core.focusedWindow
        screens = core.screens
        displays = core.displayList()
        windows = core.windowList()
        workspaces = core.workspaceList()
        targetFrames = Dictionary(uniqueKeysWithValues: core.targetFrames.map { ("\($0.key)", $0.value) })
        snapshot = core.snapshot()
    }
}
