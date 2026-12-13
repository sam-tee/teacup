import AppKit
import ApplicationServices
import os
import TeaWMCore

let wmLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "party.samtee.TeaWM", category: "wm")

/// Owns the core (wm-core.md) on the main actor: turns what the app workers see into inputs,
/// and applies the effects the core returns. This is the adapter's checklist (wm-core.md 8)
/// in one place.
@MainActor
final class WMHost {
    private(set) var core: WMCore
    private let layoutURL: URL
    /// After every input, for the status item and menu.
    var onChange: (() -> Void)?

    private var workers: [pid_t: AppWorker] = [:]
    /// The latest facts read for every window, by ID. A sync after wake must be complete,
    /// so an app that doesn't answer in time keeps its windows from here; so do fullscreen
    /// windows, which `AXWindows` may not list from another Space.
    private var lastFacts: [WindowID: WindowFacts] = [:]
    /// Windows reported to the core that it chose not to manage (dialogs, panels, tooltips),
    /// so every refresh doesn't report them again.
    private var unmanaged: Set<WindowID> = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    // The first sync (wm-core.md 8.8) and re-syncs after wake.
    private var synced = false
    private var syncGeneration = 0
    private var awaitingScans: Set<pid_t> = []
    private var scans: [pid_t: AppScan] = [:]
    private var syncDeadline: DispatchWorkItem?
    /// Worker events that arrived before the first sync, replayed after it.
    private var buffered: [(pid_t, AppEvent)] = []
    /// How long a sync waits for slow apps before going ahead without them.
    static let syncTimeout: TimeInterval = 2

    // Inputs are handled one at a time: applying effects can produce inputs (a warp reports
    // back), and those must not re-enter the core mid-input.
    private var inputs: [Input] = []
    private var handling = false

    private var tickTimer: Timer?
    private var saveWork: DispatchWorkItem?
    private var pendingSave: WMSnapshot?
    /// `save` effects come with every scroll and floating drag (wm-core.md 8.11).
    static let saveDelay: TimeInterval = 1

    /// Focus, clear-focus and raises in order, each waiting for the previous one: they touch
    /// different apps' threads, and a raise that overtook a focus would be buried by it.
    private enum Op { case focus(WindowID), raise([WindowID]), clear }
    private var ops: [Op] = []
    private var opRunning = false
    private var opToken = 0
    /// A hung app must not hold up the queue for longer than this.
    static let opTimeout: TimeInterval = 0.5

    private(set) var spaceChanges = 0

    init(config: WMConfig, layoutURL: URL) {
        self.layoutURL = layoutURL
        core = WMCore(config: config, screens: Screens.current(), snapshot: Self.loadSnapshot(layoutURL))
    }

    static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: Lifecycle

    func start() {
        let ws = NSWorkspace.shared.notificationCenter
        observe(ws, NSWorkspace.didLaunchApplicationNotification) { [weak self] n in self?.launched(n) }
        observe(ws, NSWorkspace.didTerminateApplicationNotification) { [weak self] n in self?.terminated(n) }
        observe(ws, NSWorkspace.didActivateApplicationNotification) { [weak self] n in self?.activated(n, true) }
        observe(ws, NSWorkspace.didDeactivateApplicationNotification) { [weak self] n in self?.activated(n, false) }
        observe(ws, NSWorkspace.activeSpaceDidChangeNotification) { [weak self] _ in self?.spaceChanged() }
        observe(ws, NSWorkspace.didWakeNotification) { [weak self] _ in self?.environmentChanged("wake") }
        observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) { [weak self] _ in
            self?.environmentChanged("screen parameters changed")
        }

        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), AX.messagingTimeout)
        // The first sync: every worker's start-up scan, or the deadline.
        awaitingScans = []
        for app in NSWorkspace.shared.runningApplications where Self.isManageable(app) {
            addWorker(app)
            awaitingScans.insert(app.processIdentifier)
        }
        armSyncDeadline()
        wmLog.info("started: \(self.workers.count) apps, layout \(self.layoutURL.path, privacy: .public)")
        if awaitingScans.isEmpty { finishSync() }
    }

    /// Puts every window back on screen (rescueFrames), synchronously with a deadline, then
    /// saves and stops the workers. For quit and for turning the WM off.
    func stop() {
        for (centre, o) in observers { centre.removeObserver(o) }
        observers = []
        tickTimer?.invalidate()
        tickTimer = nil
        syncDeadline?.cancel()
        if synced {
            applyNow(core.rescueFrames(), deadline: 2)
            flushSave()
        }
        for w in workers.values { w.stop() }
        workers = [:]
        FocusSink.shared.release()
        wmLog.info("stopped")
    }

    private func observe(_ centre: NotificationCenter, _ name: Notification.Name, _ body: @escaping @MainActor (Notification) -> Void) {
        let o = centre.addObserver(forName: name, object: nil, queue: .main) { n in
            MainActor.assumeIsolated { body(n) }
        }
        observers.append((centre, o))
    }

    // MARK: Apps

    /// Regular (Dock) apps only: menubar extras and agents have no windows worth tiling, and
    /// teacup itself must never send AX requests to itself.
    static func isManageable(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular && app.processIdentifier != getpid() && !app.isTerminated
    }

    private func addWorker(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard workers[pid] == nil else { return }
        let w = AppWorker(app: app, holdUntitled: synced) { [weak self] pid, event in
            // The same FIFO as the input tap's samples, so clicks stay ahead of the focus
            // changes they cause.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(pid, event) } }
        }
        workers[pid] = w
        w.start()
    }

    private func app(_ n: Notification) -> NSRunningApplication? {
        n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    }

    private func launched(_ n: Notification) {
        guard let app = app(n), Self.isManageable(app) else { return }
        addWorker(app)
    }

    private func terminated(_ n: Notification) {
        guard let app = app(n) else { return }
        let pid = app.processIdentifier
        let known = core.windowList().filter { $0.pid == pid }.map(\.id)
        wmLog.info("app quit: pid \(pid) \(app.bundleIdentifier ?? "?", privacy: .public), managed windows \(known, privacy: .public)")
        workers.removeValue(forKey: pid)?.stop()
        awaitingScans.remove(pid)
        // Quitting an app destroys its windows without a word to its observer.
        for info in core.windowList() where info.pid == pid {
            feed(.windowDisappeared(info.id))
        }
        lastFacts = lastFacts.filter { $0.value.pid != pid }
        if !synced, awaitingScans.isEmpty { finishSync() }
    }

    private func activated(_ n: Notification, _ active: Bool) {
        guard let app = app(n), app.processIdentifier != getpid() else { return }
        if active, workers[app.processIdentifier] == nil, Self.isManageable(app) {
            // An app that turned regular after launching.
            addWorker(app)
            return
        }
        workers[app.processIdentifier]?.refresh(active ? .activated : .deactivated)
    }

    private func spaceChanged() {
        spaceChanges += 1
        // Spike 3 never saw this in a command-line process; logged so the real app shows it does.
        wmLog.info("active Space changed (\(self.spaceChanges) so far); re-reading fullscreen states")
        for w in workers.values { w.refresh(.space) }
    }

    /// Wake, display changes, Dock or menu bar changes: new screens, every frame re-sent, and
    /// a complete re-sync in case notifications were missed meanwhile.
    func environmentChanged(_ why: String) {
        wmLog.info("\(why, privacy: .public): re-reading screens and re-syncing")
        let screens = Screens.current()
        if !screens.isEmpty { feed(.screensChanged(screens)) }
        resync()
    }

    /// Asks every app for its windows again, then sends one complete `syncWindows`.
    func resync() {
        guard synced else { return }
        syncGeneration += 1
        scans = [:]
        awaitingScans = Set(workers.keys)
        for w in workers.values { w.scan(generation: syncGeneration) }
        armSyncDeadline()
        if awaitingScans.isEmpty { finishSync() }
    }

    private func armSyncDeadline() {
        syncDeadline?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.awaitingScans.isEmpty else { return }
                wmLog.notice("sync: no answer from pids \(self.awaitingScans.sorted().map(String.init).joined(separator: " "), privacy: .public); going ahead without them")
                self.finishSync()
            }
        }
        syncDeadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.syncTimeout, execute: work)
    }

    private func finishSync() {
        syncDeadline?.cancel()
        syncDeadline = nil
        let silent = awaitingScans
        awaitingScans = []
        var all: [WindowFacts] = []
        for scan in scans.values {
            all += scan.windows
            for f in scan.windows { lastFacts[f.id] = f }
        }
        var listed = Set(all.map(\.id))
        let live = WindowServer.liveWindowIDs()
        for info in core.windowList() where !listed.contains(info.id) && live.contains(info.id) {
            // Apps that didn't answer keep their windows. So do fullscreen windows, which
            // AX may not list from another Space.
            guard silent.contains(info.pid) || info.isFullscreen, let f = lastFacts[info.id] else { continue }
            all.append(f)
            listed.insert(f.id)
        }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let focused = front.flatMap { scans[$0] }.flatMap { $0.focused ?? $0.main }
        scans = [:]
        let first = !synced
        synced = true
        feed(.syncWindows(all, focused: focused))
        if first {
            wmLog.info("first sync: \(all.count) windows, \(self.core.windowList().count) managed")
            let replay = buffered
            buffered = []
            for (pid, e) in replay { received(pid, e) }
        }
    }

    // MARK: Worker events

    private func received(_ pid: pid_t, _ event: AppEvent) {
        guard workers[pid] != nil else { return } // a worker stopped since
        if case .scanned(let scan, let purpose) = event {
            scanned(pid, scan, purpose)
            return
        }
        guard synced else {
            buffered.append((pid, event))
            return
        }
        switch event {
        case .scanned:
            break
        case .created(let f, let axWindows):
            lastFacts[f.id] = f
            discovered(f, axWindows: axWindows)
        case .destroyed(let id):
            lastFacts[id] = nil
            unmanaged.remove(id)
            let wasKnown = core.knows(id)
            feed(.windowDisappeared(id))
            if wasKnown { pruneDeadTabs(again: true) }
        case .userFrame(let id, let r):
            feed(.frameReported(id, r, requested: nil))
        case .frameRead(let id, let r, let requested):
            feed(.frameReported(id, r, requested: requested))
        case .minimised(let id, let on):
            feed(on ? .windowMinimised(id) : .windowRestored(id))
        case .appHidden(let on, let ids):
            for id in ids where core.knows(id) { feed(on ? .windowMinimised(id) : .windowRestored(id)) }
        case .title(let id, let title):
            lastFacts[id]?.title = title
            if core.knows(id) { feed(.titleChanged(id, title)) }
        case .refresh(let scan, let reason):
            refreshed(pid, scan, reason)
        }
    }

    private func scanned(_ pid: pid_t, _ scan: AppScan?, _ purpose: ScanPurpose) {
        let counts = !synced ? purpose == .start : purpose == .sync(syncGeneration)
        if counts, awaitingScans.contains(pid) {
            awaitingScans.remove(pid)
            if let scan { scans[pid] = scan }
            if awaitingScans.isEmpty { finishSync() }
            return
        }
        // An app launched (or turned regular) after the sync: its windows are new.
        guard synced, purpose == .start, let scan else { return }
        for f in scan.windows {
            lastFacts[f.id] = f
            if !core.knows(f.id) { discovered(f, axWindows: scan.ids) }
        }
    }

    /// A window ID the core may not know: a new window, or a background tab coming forward.
    /// Tabs are only considered once one of the same app's managed windows has left
    /// `AXWindows` while still existing (wm-core.md 8.6), or a genuinely new window with an
    /// identical frame would be taken for a tab.
    private func discovered(_ f: WindowFacts, axWindows: Set<WindowID>) {
        if core.knows(f.id) {
            feed(.windowAppeared(f)) // refreshes its state
            return
        }
        if unmanaged.contains(f.id) { return }
        let gone = core.windowList().filter { $0.pid == f.pid && !axWindows.contains($0.id) && !$0.isMinimised && !$0.isFullscreen }
        if !gone.isEmpty, !WindowServer.liveWindowIDs().isDisjoint(with: gone.map(\.id)) {
            feed(.tabSwitched(f))
        } else {
            feed(.windowAppeared(f))
        }
        if !core.knows(f.id) { unmanaged.insert(f.id) }
    }

    /// After activation, deactivation, a focus or main window change, or a Space change.
    private func refreshed(_ pid: pid_t, _ scan: AppScan, _ reason: RefreshReason) {
        let ids = scan.ids
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        let focusTarget = reason.isFocus && frontmost ? (scan.focused ?? scan.main) : nil
        for f in scan.windows {
            lastFacts[f.id] = f
            guard let info = core.window(f.id) else {
                // Missed somehow (no AXWindowCreated, as for a dragged-out tab); the focus
                // target is dealt with below.
                if f.id != focusTarget, f.id != scan.main { discovered(f, axWindows: ids) }
                continue
            }
            if info.id == f.id {
                // Spike 3: entering fullscreen fires nothing on the window itself.
                if info.isFullscreen != f.isFullscreen { feed(.fullscreenChanged(f.id, isFullscreen: f.isFullscreen)) }
            } else if ids.contains(info.id) {
                // A tab of a group listed next to its group: dragged out (spike 4).
                feed(.tabDetached(f))
            }
        }
        // Tab switches arrive as main window changes, in the background as well as in front.
        if let main = scan.main, main != focusTarget, let f = scan.windows.first(where: { $0.id == main }) {
            if !core.knows(main) {
                discovered(f, axWindows: ids)
            } else if core.window(main)?.id != main {
                feed(.tabSwitched(f))
            }
        }
        // Only the frontmost app's focus is the user's focus: a background app's main window
        // changes when we raise its floating window, and must not switch workspace.
        guard let target = focusTarget else { return }
        // A dialog or sheet has focus: its main window says where the app is.
        let candidates = [scan.focused, scan.main].compactMap { $0 }
        for id in candidates where !core.knows(id) {
            guard let f = scan.windows.first(where: { $0.id == id }) else { continue }
            discovered(f, axWindows: ids)
        }
        for id in candidates where core.knows(id) && core.window(id)?.id != id {
            if let f = scan.windows.first(where: { $0.id == id }) { feed(.tabSwitched(f)) }
        }
        let id = candidates.first { core.knows($0) } ?? target
        let there = core.window(id)?.workspace
        if there != core.currentWorkspace {
            wmLog.info("app focus: \(id) on workspace \(there.map(String.init) ?? "-", privacy: .public), current \(self.core.currentWorkspace)")
            dropVanishedWindows()
        }
        feed(.focusChanged(id))
    }

    /// ⌘Q on the last window of a workspace: macOS activates the next app, often one on
    /// another workspace, before it reports the quit, and the quitting app's observer says
    /// nothing. So the focus change would arrive while its windows still seemed to be here,
    /// the close rule (4.3) wouldn't apply, and teacup would follow macOS away. By then the
    /// windows have left the window server: report them gone first.
    private func dropVanishedWindows() {
        let here = core.windowList().filter { $0.workspace == core.currentWorkspace && !$0.isMinimised && !$0.isFullscreen }
        guard !here.isEmpty else { return }
        let live = WindowServer.liveWindowIDs()
        guard !live.isEmpty else { return } // the call failed: don't drop everything
        for w in here where !live.contains(w.id) {
            wmLog.info("window \(w.id) left the window server unreported: treating it as closed")
            feed(.windowDisappeared(w.id))
        }
    }

    /// Background tabs die silently when their window closes (wm-core.md 8.6): check every
    /// tab group against the window server, now and again shortly after.
    private func pruneDeadTabs(again: Bool) {
        let groups = core.windowList().filter { !$0.tabs.isEmpty }
        if !groups.isEmpty {
            let live = WindowServer.liveWindowIDs()
            for g in groups {
                for id in [g.id] + g.tabs where !live.contains(id) { feed(.windowDisappeared(id)) }
            }
        }
        if again {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                MainActor.assumeIsolated { self?.pruneDeadTabs(again: false) }
            }
        }
    }

    // MARK: Inputs from the module (keys, CLI, swipes, pointer)

    func run(_ command: Command) {
        guard synced else { return }
        feed(.command(command))
    }

    func configChanged(_ config: WMConfig) {
        feed(.configChanged(config))
    }

    func pointerMoved(_ p: Point) {
        guard synced, core.config.focusFollowsMouse else { return }
        feed(.pointerMoved(p))
    }

    func pointerClicked(_ p: Point) {
        guard synced else { return }
        // A click on the revealed menu bar, the Dock or a panel isn't a click on the window
        // behind it.
        if let hit = core.hitTest(p), !isInFront(hit.window, at: p) { return }
        feed(.pointerClicked(p))
    }

    /// Sends every window to its rescue frame and keeps running. The core still thinks the
    /// windows are where it put them, so they stay put until the layout next changes, or
    /// `reapply`.
    func rescue() {
        for (id, r) in core.rescueFrames() { worker(for: id)?.setFrame(id, r) }
    }

    func reapply() { feed(.reapply) }

    // MARK: The core

    private func feed(_ input: Input) {
        inputs.append(input)
        guard !handling else { return }
        handling = true
        while !inputs.isEmpty {
            let next = inputs.removeFirst()
            apply(core.handle(next, at: Self.now()))
        }
        handling = false
        onChange?()
    }

    private func apply(_ effects: [Effect]) {
        for effect in effects {
            switch effect {
            case .setFrame(let id, let r):
                worker(for: id)?.setFrame(id, r)
            case .focus(let id, _):
                enqueue(.focus(id))
            case .clearFocus:
                enqueue(.clear)
            case .raiseFloating(let ids):
                // Raising a window of the app that has focus makes it that app's key window,
                // which comes back as a focus change and undoes the focus just given. Those
                // stay under the focused window; other apps' floating windows go on top.
                let focused = core.focusedWindow
                let focusedPid = focused.flatMap { lastFacts[$0]?.pid ?? core.window($0)?.pid }
                let raise = ids.filter { id in id == focused || focusedPid == nil || pid(of: id) != focusedPid }
                if !raise.isEmpty { enqueue(.raise(raise)) }
            case .warpPointer(_, let frame, _, let onlyIfOutside):
                warp(to: frame, onlyIfOutside: onlyIfOutside)
            case .requestTick(let at):
                scheduleTick(at)
            case .save(let snap):
                scheduleSave(snap)
            }
        }
    }

    private func pid(of id: WindowID) -> pid_t? { lastFacts[id]?.pid ?? core.window(id)?.pid }

    private func worker(for id: WindowID) -> AppWorker? {
        pid(of: id).flatMap { workers[$0] }
    }

    // MARK: Focus and raising, in order

    private func enqueue(_ op: Op) {
        switch op {
        case .focus, .clear:
            // Fast key repeat: only the newest focus matters.
            ops.removeAll { if case .raise = $0 { false } else { true } }
        case .raise:
            ops.removeAll { if case .raise = $0 { true } else { false } }
        }
        ops.append(op)
        runOps()
    }

    private func runOps() {
        guard !opRunning, !ops.isEmpty else { return }
        opRunning = true
        opToken += 1
        let token = opToken
        let done: @Sendable () -> Void = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.opFinished(token) } }
        }
        // The watchdog: a hung app's AX calls can take a while to time out.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.opTimeout) { [weak self] in
            MainActor.assumeIsolated { self?.opFinished(token) }
        }
        switch ops.removeFirst() {
        case .focus(let id):
            guard let w = worker(for: id) else { return done() }
            w.focus(id, done: done)
        case .clear:
            // Nothing to focus here: make teacup frontmost rather than leave keys going to a
            // parked window. Not Finder: its windows on other workspaces would come back as
            // an external focus change and switch workspace.
            FocusSink.shared.take()
            done()
        case .raise(let ids):
            raise(ids[...], done: done)
            // An app that was just activated brings all its windows forward a moment later,
            // over the floating ones: raise them once more after that.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.ops.contains(where: { if case .raise = $0 { true } else { false } }) else { return }
                    self.raise(ids[...], done: {})
                }
            }
        }
    }

    /// Bottom to top, one after another across apps' threads.
    private func raise(_ ids: ArraySlice<WindowID>, done: @escaping @Sendable () -> Void) {
        guard let id = ids.first else { return done() }
        guard let w = worker(for: id) else { return raise(ids.dropFirst(), done: done) }
        let rest = Array(ids.dropFirst())
        w.raise(id) { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.raise(rest[...], done: done) } }
        }
    }

    private func opFinished(_ token: Int) {
        guard token == opToken, opRunning else { return }
        opRunning = false
        runOps()
    }

    // MARK: Pointer

    /// Mouse follows focus (design 4.3). Then reports the warp, so the movement can't cause
    /// hover focus (wm-core.md 8.2).
    private func warp(to frame: Rect, onlyIfOutside: Bool) {
        if onlyIfOutside, let loc = CGEvent(source: nil)?.location,
           frame.contains(Point(x: Double(loc.x), y: Double(loc.y))) { return }
        let p = Point(x: frame.midX.rounded(), y: frame.midY.rounded())
        CGWarpMouseCursorPosition(CGPoint(x: p.x, y: p.y))
        // Without this the pointer ignores the mouse for a moment after a warp.
        CGAssociateMouseAndMouseCursorPosition(1)
        feed(.pointerWarped(p))
    }

    /// One timer, replaced by each request (wm-core.md 8.3).
    private func scheduleTick(_ at: TimeInterval) {
        tickTimer?.invalidate()
        let t = Timer(timeInterval: max(0, at - Self.now()), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickFired() }
        }
        RunLoop.main.add(t, forMode: .common)
        tickTimer = t
    }

    private func tickFired() {
        tickTimer = nil
        wmLog.debug("hover tick at \(String(describing: CGEvent(source: nil)?.location), privacy: .public)")
        // Hover is about to focus what the core thinks is under the pointer. If something
        // else is in front there (a menu, the revealed menu bar, the Dock, Spotlight, a
        // notification), focusing the window behind would close or hide it. One window-list
        // read per hover, not per move.
        if let loc = CGEvent(source: nil)?.location {
            let p = Point(x: Double(loc.x), y: Double(loc.y))
            if let hit = core.hitTest(p), !isInFront(hit.window, at: p) {
                wmLog.debug("hover: \(hit.window) is covered at \(p, privacy: .public) by \(String(describing: WindowServer.topWindow(at: p, displays: self.core.screens.map(\.frame))), privacy: .public)")
                // A point over no window cancels the pending hover.
                feed(.pointerMoved(Point(x: -1e7, y: -1e7)))
                return
            }
            // Where the pointer is now, not where the last throttled sample said: a move from
            // before a key press can arrive after that key's warp and start a hover on the old
            // window. At the warp point this cancels it; elsewhere it's the same hover.
            feed(.pointerMoved(p))
        }
        feed(.tick)
    }

    /// Whether `window` (or one of its tabs) is the front-most window at `p`.
    private func isInFront(_ window: WindowID, at p: Point) -> Bool {
        guard let top = WindowServer.topWindow(at: p, displays: core.screens.map(\.frame)) else { return true }
        if top.id == window { return true }
        return core.window(top.id)?.id == window
    }

    // MARK: Saving (debounced, atomic)

    private func scheduleSave(_ snap: WMSnapshot) {
        pendingSave = snap
        guard saveWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.flushSave() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveDelay, execute: work)
    }

    func flushSave() {
        saveWork?.cancel()
        saveWork = nil
        guard let snap = pendingSave else { return }
        pendingSave = nil
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: layoutURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try enc.encode(snap).write(to: layoutURL, options: .atomic)
        } catch {
            wmLog.error("could not save \(self.layoutURL.path, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    static func loadSnapshot(_ url: URL) -> WMSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(WMSnapshot.self, from: data)
        } catch {
            wmLog.error("ignoring \(url.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    // MARK: Writing frames synchronously (quit, off, rescue on the way out)

    /// Writes frames on every app's thread at once and waits, at most `deadline` seconds in
    /// all. A hung app's windows are left where they are rather than holding up quitting.
    private func applyNow(_ frames: [WindowID: Rect], deadline: TimeInterval) {
        var byWorker: [pid_t: [WindowID: Rect]] = [:]
        for (id, r) in frames {
            guard let pid = lastFacts[id]?.pid ?? core.window(id)?.pid, workers[pid] != nil else { continue }
            byWorker[pid, default: [:]][id] = r
        }
        let end = DispatchTime.now() + deadline
        var waits: [(String, DispatchSemaphore)] = []
        for (pid, f) in byWorker {
            let done = DispatchSemaphore(value: 0)
            workers[pid]!.setFramesNow(f, done: done)
            waits.append((workers[pid]!.name, done))
        }
        for (name, sem) in waits where sem.wait(timeout: end) == .timedOut {
            wmLog.error("\(name, privacy: .public) didn't take its rescue frames in time")
        }
        wmLog.info("rescued \(frames.count) windows")
    }

    // MARK: Queries for the module

    var isSynced: Bool { synced }
    var appCount: Int { workers.count }
}

/// Something harmless to hold keyboard focus on an empty workspace: an invisible 1×1 window
/// of teacup's own. Checked with `lsappinfo front` in the live test: a plain
/// `NSApp.activate()` is refused (cooperative activation since macOS 14, and the active app
/// never yields), while this window plus `activate(ignoringOtherApps:)` brings teacup to the
/// front, and focusing a window afterwards takes it away again as usual.
@MainActor
final class FocusSink {
    static let shared = FocusSink()

    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    private lazy var window: NSWindow = {
        let w = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless],
                          backing: .buffered, defer: false)
        w.alphaValue = 0
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        return w
    }()

    private var used = false

    func take() {
        used = true
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func release() {
        if used { window.orderOut(nil) }
    }
}
