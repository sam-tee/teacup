import AppKit
import ApplicationServices
import os
import TeaWMCore

let wmLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "party.samtee.TeaWM", category: "wm")

/// Owns the core (wm-core) on the main actor: turns what the app workers see into inputs,
/// and applies the effects the core returns. This is the adapter's checklist (wm-core 8)
/// in one place.
@MainActor
final class WMHost {
    private(set) var core: WMCore
    private let layoutURL: URL
    /// After every input, for the status item and menu.
    var onChange: (() -> Void)?
    /// teacup's own overlays that take no clicks (the swipe preview): hover and clicks look
    /// past them to the window behind.
    var ignoredWindows: () -> Set<WindowID> = { [] }

    private var workers: [pid_t: AppWorker] = [:]
    /// The latest facts read for every window, by ID. A sync after wake must be complete,
    /// so an app that doesn't answer in time keeps its windows from here; so do fullscreen
    /// windows, which `AXWindows` may not list from another Space.
    private var lastFacts: [WindowID: WindowFacts] = [:]
    /// Windows reported to the core that it chose not to manage (dialogs, panels, tooltips),
    /// so every refresh doesn't report them again.
    private var unmanaged: Set<WindowID> = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    // The first sync (wm-core 8.8) and re-syncs after wake.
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
    /// `save` effects come with every scroll and floating drag (wm-core 8.11).
    static let saveDelay: TimeInterval = 1

    /// Focus, clear-focus and raises in order, each waiting for the previous one: they touch
    /// different apps' threads, and a raise that overtook a focus would be buried by it.
    private enum Op { case focus(WindowID, generation: Int), raise([WindowID]), clear }
    private var ops: [Op] = []
    private var opRunning = false
    private var opToken = 0
    /// Counts changes of the core's focus. A focus waiting on a hung app's thread checks it
    /// when it finally runs, so it can't take focus back from where you've gone since.
    private let focusGeneration = OSAllocatedUnfairLock(initialState: 0)
    /// A hung app must not hold up the queue for longer than this.
    static let opTimeout: TimeInterval = 0.5

    private(set) var spaceChanges = 0
    /// Speed figures for `status`.
    private(set) var stats = WMStats()

    // Wake and display changes: one pass once a burst of notifications has settled, then a
    // second a while later, because macOS moves windows again a moment after waking.
    private var environmentWork: DispatchWorkItem?
    private var settleWork: DispatchWorkItem?
    static let environmentCoalesce: TimeInterval = 0.25
    static let environmentSettle: TimeInterval = 2
    /// Apps that answered a re-sync's scan with nothing (AX timed out, as it can just after
    /// wake). Like apps that didn't answer at all, they keep their windows.
    private var unanswered: Set<pid_t> = []

    /// Polls `AXFullScreen` while a window is fullscreen: leaving may fire nothing else.
    private var fullscreenPoll: Timer?
    static let fullscreenPollInterval: TimeInterval = 2
    /// The last window that closed or was hidden on the current workspace, for the log
    /// around the quit rule.
    private var lastLoss: (time: TimeInterval, pid: pid_t)?

    init(config: WMConfig, layoutURL: URL) {
        self.layoutURL = layoutURL
        core = WMCore(config: config, screens: Screens.current(), snapshot: Self.loadSnapshot(layoutURL))
    }

    static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static func seconds(since start: UInt64) -> TimeInterval {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
    }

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
        // A wake re-sync waits for this while the screen is locked (see applyEnvironment).
        observe(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsUnlocked")) { [weak self] _ in
            self?.unlocked()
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
        environmentWork?.cancel()
        settleWork?.cancel()
        fullscreenPoll?.invalidate()
        fullscreenPoll = nil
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
        let known = core.windowList().filter { $0.pid == pid }
        wmLog.info("app quit: pid \(pid) \(app.bundleIdentifier ?? "?", privacy: .public), managed windows \(known.map(\.id), privacy: .public)")
        workers.removeValue(forKey: pid)?.stop()
        awaitingScans.remove(pid)
        // What it answered before it quit: a sync would bring its windows back.
        scans[pid] = nil
        // Quitting an app destroys its windows without a word to its observer. The background
        // tabs first, or one of them would stand in for the window.
        for info in known {
            if info.workspace == core.currentWorkspace { lastLoss = (Self.now(), pid) }
            for id in info.tabs + [info.id] { feed(.windowDisappeared(id)) }
        }
        lastFacts = lastFacts.filter { $0.value.pid != pid }
        // The last app a sync (the first, or a re-sync) was waiting for.
        if syncDeadline != nil, awaitingScans.isEmpty { finishSync() }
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
    /// a complete re-sync in case notifications were missed meanwhile. Display changes come
    /// in bursts, so this waits for them to stop first.
    func environmentChanged(_ why: String) {
        wmLog.info("\(why, privacy: .public): re-reading screens and re-syncing shortly")
        environmentWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.applyEnvironment() } }
        environmentWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.environmentCoalesce, execute: work)
    }

    private func applyEnvironment() {
        environmentWork = nil
        let screens = Screens.current()
        wmLog.info("screens: \(screens.map { "\($0.id) \($0.name) \($0.uuid ?? "no UUID") \($0.frame) visible \($0.visibleFrame)" }.joined(separator: "; "), privacy: .public)")
        if !screens.isEmpty { feed(.screensChanged(screens)) }
        // Woken to the lock screen, apps listed only some of their windows (the first test
        // of step 4 lost every window parked on another workspace). Re-sync once unlocked.
        if Self.screenIsLocked() {
            wmLog.info("screen is locked: re-syncing once it's unlocked")
            resyncOnUnlock = true
        } else {
            resync()
        }
        // macOS moves windows again a moment after wake or a display change, and the screens'
        // visible frames can settle late: once it's quiet, read them again and send every
        // frame once more.
        settleWork?.cancel()
        let settle = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.settleWork = nil
                let now = Screens.current()
                guard !now.isEmpty else { return }
                wmLog.info("settled after the environment change: sending every frame again\(now == self.core.screens ? "" : " (screens changed meanwhile)", privacy: .public)")
                self.feed(.screensChanged(now))
            }
        }
        settleWork = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.environmentSettle, execute: settle)
    }

    private var resyncOnUnlock = false

    private func unlocked() {
        guard resyncOnUnlock else { return }
        resyncOnUnlock = false
        wmLog.info("unlocked: re-syncing")
        environmentChanged("unlock")
    }

    static func screenIsLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    /// Asks every app for its windows again, then sends one complete `syncWindows`.
    func resync() {
        guard synced else { return }
        syncGeneration += 1
        scans = [:]
        unanswered = []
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
        let silent = awaitingScans.union(unanswered)
        awaitingScans = []
        unanswered = []
        let live = WindowServer.liveWindowIDs()
        // Listed, but their apps were too slow to describe them: as if those hadn't answered.
        let unread = scans.values.reduce(into: Set<WindowID>()) { $0.formUnion($1.unread) }
        var all: [WindowFacts] = []
        for scan in scans.values {
            // A window can have closed since its app answered, while the sync waited for others.
            // An empty list means the call failed: don't drop everything.
            for f in scan.windows where live.isEmpty || live.contains(f.id) {
                all.append(f)
                lastFacts[f.id] = f
            }
        }
        var listed = Set(all.map(\.id))
        let shown = WindowServer.shownWindowIDs()
        var unlisted: [WindowID] = []
        for info in core.windowList() where !listed.contains(info.id) && live.contains(info.id) {
            // Apps that didn't answer keep their windows; fullscreen windows may not be listed
            // from another Space. And an app can list only some of its windows (after wake, on
            // the lock screen): a window it left out that's still shown, parked or not, is kept
            // too. One that exists but isn't shown is usually a background tab now (step 4
            // test: a Finder tab kept as a column of its own), so it goes; it comes back as a
            // tab when it's selected. A tab group is accounted for if one of its tabs is listed.
            guard let f = lastFacts[info.id], !info.tabs.contains(where: listed.contains) else { continue }
            let answered = !silent.contains(info.pid) && !unread.contains(info.id) && !info.isFullscreen
            if answered {
                guard info.isMinimised || shown.contains(info.id) else { continue }
                unlisted.append(info.id)
            }
            all.append(f)
            listed.insert(f.id)
        }
        if !unlisted.isEmpty {
            wmLog.notice("sync: windows \(unlisted.map(String.init).joined(separator: " "), privacy: .public) are still shown but their apps didn't list them; keeping them")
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
        if all.contains(where: \.isFullscreen) { armFullscreenPoll() }
    }

    // MARK: Worker events

    private func received(_ pid: pid_t, _ event: AppEvent) {
        let start = DispatchTime.now().uptimeNanoseconds
        defer { stats.recordEvent(Self.seconds(since: start), kind: event.kindName) }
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
            // Finder swaps window IDs as tabs change, so the element AX says was destroyed can
            // map to an ID that's still alive: another window's tab (step 4: closing the
            // window left of a tabbed one took a tab from that one). Trust the window server
            // instead: whatever of this app's windows and tabs it no longer has is gone.
            if WindowServer.liveWindowIDs().contains(id) {
                wmLog.info("AX says window \(id) closed, but the window server still has it; checking \(self.workers[pid]?.name ?? "pid \(pid)", privacy: .public)'s windows instead")
                pruneDead(pid: pid, again: true)
                break
            }
            lastFacts[id] = nil
            unmanaged.remove(id)
            let wasKnown = core.knows(id)
            if wasKnown, core.window(id)?.workspace == core.currentWorkspace { lastLoss = (Self.now(), pid) }
            feed(.windowDisappeared(id))
            // Its background tabs die silently with it (wm-core 8.6), and the last one may stand
            // in for the window by now.
            if wasKnown { pruneDead(pid: pid, again: true) }
        case .userFrame(let id, let r):
            feed(.frameReported(id, r, requested: nil))
        case .frameRead(let id, let r, let requested, let latency):
            stats.recordFrame(app: workers[pid]?.name ?? "pid \(pid)", latency: latency, reachedTarget: r.isClose(to: requested))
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
            if let scan {
                scans[pid] = scan
            } else if synced {
                // An AX timeout, not an app with no windows: don't let the sync forget them.
                wmLog.notice("sync: pid \(pid) didn't answer AX; keeping its windows as they were")
                unanswered.insert(pid)
            }
            if awaitingScans.isEmpty { finishSync() }
            return
        }
        guard purpose == .start, let scan else { return }
        // An app launched while the first sync waits for others: the sync takes its windows too.
        guard synced else {
            scans[pid] = scan
            return
        }
        // An app launched (or turned regular) after the sync: its windows are new.
        for f in scan.windows {
            lastFacts[f.id] = f
            if !core.knows(f.id) { discovered(f, axWindows: scan.ids) }
        }
    }

    /// A window ID the core may not know: a new window, or a background tab coming forward.
    /// Tabs are only considered once one of the same app's managed windows has left
    /// `AXWindows` while still existing (wm-core 8.6), or a genuinely new window with an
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
        if f.isFullscreen { armFullscreenPoll() }
    }

    /// After activation, deactivation, a focus or main window change, or a Space change.
    private func refreshed(_ pid: pid_t, _ scan: AppScan, _ reason: RefreshReason) {
        let ids = scan.ids
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        let focusTarget = reason.isFocus && frontmost ? (scan.focused ?? scan.main) : nil
        var leftFullscreen: [WindowID] = []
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
                if info.isFullscreen != f.isFullscreen {
                    wmLog.info("window \(f.id) fullscreen \(f.isFullscreen ? "on" : "off", privacy: .public) (refresh after \(String(describing: reason), privacy: .public))")
                    feed(.fullscreenChanged(f.id, isFullscreen: f.isFullscreen))
                    if f.isFullscreen { armFullscreenPoll() } else { leftFullscreen.append(f.id) }
                }
            } else if ids.contains(info.id) {
                detachTab(f, from: info, scan: scan)
            }
        }
        // A window back from fullscreen keeps macOS's focus, but nothing may say so: no
        // activation, no focus change. Tell the core if it's the frontmost app's focus.
        if focusTarget == nil, frontmost, let back = (scan.focused ?? scan.main), leftFullscreen.contains(back) {
            feed(.focusChanged(back))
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
        var lastInput: TimeInterval?
        if let there, there != core.currentWorkspace {
            catchUpBeforeLeaving()
            lastInput = Self.lastUserInput()
            let now = Self.now()
            let loss = lastLoss.map { l in
                let running = NSRunningApplication(processIdentifier: l.pid).map { !$0.isTerminated } ?? false
                return String(format: "last loss here %.2f s ago (pid \(l.pid) %@)", now - l.time, running ? "still running" : "gone")
            } ?? "no loss here yet"
            wmLog.info("app focus: \(id) on workspace \(there), current \(self.core.currentWorkspace); \(loss, privacy: .public), last key or click \(String(format: "%.2f", now - lastInput!), privacy: .public) s ago")
        }
        feed(.focusChanged(id, lastInput: lastInput))
        if let there, core.currentWorkspace != there {
            wmLog.info("stayed on workspace \(self.core.currentWorkspace): the activation was taken to be macOS's (close rule)")
        }
    }

    /// Before following an activation to another workspace, catch up on what may have been
    /// missed on this one, so the close rule (4.3) can tell macOS's activation from yours.
    ///  * ⌘Q on the last window of a workspace: macOS activates the next app, often one on
    ///    another workspace, before it reports the quit, and the quitting app's observer says
    ///    nothing. By then the windows have left the window server: report them gone.
    ///  * ⌘H: the same race with `AXApplicationHidden`. Hidden windows stay in the window
    ///    server, but their app says it's hidden: report them hidden.
    private func catchUpBeforeLeaving() {
        let here = core.windowList().filter { $0.workspace == core.currentWorkspace && !$0.isMinimised && !$0.isFullscreen }
        guard !here.isEmpty else { return }
        let live = WindowServer.liveWindowIDs()
        var hidden: [pid_t: Bool] = [:]
        for w in here {
            // An empty list means the call failed: don't drop everything.
            if !live.isEmpty, !live.contains(w.id) {
                wmLog.info("window \(w.id) left the window server unreported: treating it as closed")
                lastLoss = (Self.now(), w.pid)
                feed(.windowDisappeared(w.id))
                continue
            }
            let isHidden = hidden[w.pid] ?? (NSRunningApplication(processIdentifier: w.pid)?.isHidden ?? false)
            hidden[w.pid] = isHidden
            if isHidden {
                wmLog.info("window \(w.id)'s app is hidden, unreported: treating it as hidden")
                lastLoss = (Self.now(), w.pid)
                feed(.windowMinimised(w.id))
            }
        }
    }

    /// When you last pressed a key or clicked, in any app, on the core's clock. With nothing
    /// since a window closed, an activation is macOS's for a little longer (wm-core 4).
    private static func lastUserInput() -> TimeInterval {
        let kinds: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let ago = kinds.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
        return now() - ago
    }

    /// A member of a tab group is listed next to the group's current window, so one of them
    /// was dragged out (spike 4). Usually the member. But if the group's window has left the
    /// column while the member sits where it was, the selected tab was dragged out and the
    /// member is the tab now selected in its place.
    private func detachTab(_ f: WindowFacts, from group: WindowInfo, scan: AppScan) {
        if let slot = group.frame, let g = scan.windows.first(where: { $0.id == group.id }),
           g.frame.origin.distance(to: slot.origin) > 2, f.frame.origin.distance(to: slot.origin) <= 2
        {
            wmLog.info("tab \(group.id) was dragged out of its group; \(f.id) is the group's tab now")
            feed(.tabSwitched(f))
            feed(.tabDetached(g))
        } else {
            wmLog.info("tab \(f.id) was dragged out of \(group.id)'s group")
            feed(.tabDetached(f))
        }
    }

    private func armFullscreenPoll() {
        guard fullscreenPoll == nil else { return }
        let t = Timer(timeInterval: Self.fullscreenPollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollFullscreen() }
        }
        RunLoop.main.add(t, forMode: .common)
        fullscreenPoll = t
    }

    /// Only the apps with a fullscreen window, and only `AXFullScreen`; stops when none is left.
    private func pollFullscreen() {
        let pids = Set(core.windowList().filter(\.isFullscreen).map(\.pid))
        guard !pids.isEmpty else {
            fullscreenPoll?.invalidate()
            fullscreenPoll = nil
            return
        }
        for pid in pids { workers[pid]?.recheckFullscreen() }
    }

    /// One app's windows and tabs against the window server, now and again shortly after
    /// (a closing window can linger there for a moment). Those it no longer has are gone.
    private func pruneDead(pid: pid_t, again: Bool) {
        let mine = core.windowList().filter { $0.pid == pid }
        let live = WindowServer.liveWindowIDs()
        if !mine.isEmpty, !live.isEmpty {
            for w in mine {
                for id in [w.id] + w.tabs where !live.contains(id) {
                    wmLog.info("window \(id) is gone from the window server: closed")
                    if id == w.id, w.workspace == core.currentWorkspace { lastLoss = (Self.now(), pid) }
                    lastFacts[id] = nil
                    unmanaged.remove(id)
                    feed(.windowDisappeared(id))
                }
            }
        }
        if again {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                MainActor.assumeIsolated { self?.pruneDead(pid: pid, again: false) }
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
            let workspace = core.currentWorkspace
            let focused = core.focusedWindow
            let start = DispatchTime.now().uptimeNanoseconds
            let effects = core.handle(next, at: Self.now())
            stats.recordCore(Self.seconds(since: start), kind: next.kindName)
            if core.currentWorkspace != workspace { lastLoss = nil }
            if core.focusedWindow != focused { focusGeneration.withLock { $0 += 1 } }
            apply(effects)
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
                enqueue(.focus(id, generation: focusGeneration.withLock { $0 }))
            case .clearFocus:
                enqueue(.clear)
            case .raiseFloating(let ids):
                let raise = raisable(ids)
                if !raise.isEmpty { enqueue(.raise(raise)) }
            case .warpPointer(_, let frame, _, let onlyIfOutside),
                 .warpPointerToDisplay(_, let frame, let onlyIfOutside):
                warp(to: frame, onlyIfOutside: onlyIfOutside)
            case .requestTick(let at):
                scheduleTick(at)
            case .save(let snap):
                scheduleSave(snap)
            }
        }
    }

    /// Raising a window of the app that has focus makes it that app's key window, which comes
    /// back as a focus change and undoes the focus just given. Those stay under the focused
    /// window; other apps' floating windows go on top.
    private func raisable(_ ids: [WindowID]) -> [WindowID] {
        let focused = core.focusedWindow
        let focusedPid = focused.flatMap { pid(of: $0) }
        return ids.filter { id in id == focused || focusedPid == nil || pid(of: id) != focusedPid }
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
        case .focus(let id, let generation):
            guard let w = worker(for: id) else { return done() }
            let current = focusGeneration
            w.focus(id, isWanted: { current.withLock { $0 } == generation }, done: done)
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
                    // Focus may have moved since, to one of these windows' apps.
                    self.raise(self.raisable(ids)[...], done: {})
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
    /// hover focus (wm-core 8.2).
    private func warp(to frame: Rect, onlyIfOutside: Bool) {
        if onlyIfOutside, let loc = CGEvent(source: nil)?.location,
           frame.contains(Point(x: Double(loc.x), y: Double(loc.y))) { return }
        let p = Point(x: frame.midX.rounded(), y: frame.midY.rounded())
        CGWarpMouseCursorPosition(CGPoint(x: p.x, y: p.y))
        // Without this the pointer ignores the mouse for a moment after a warp.
        CGAssociateMouseAndMouseCursorPosition(1)
        feed(.pointerWarped(p))
    }

    /// One timer, replaced by each request (wm-core 8.3).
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
                wmLog.debug("hover: \(hit.window) is covered at \(p, privacy: .public) by \(String(describing: WindowServer.topWindow(at: p, displays: self.core.screens.map(\.frame), ignoring: self.ignoredWindows())), privacy: .public)")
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
        guard let top = WindowServer.topWindow(at: p, displays: core.screens.map(\.frame), ignoring: ignoredWindows()) else { return true }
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

    /// The speed figures, with AX timeouts by app name.
    func statsLines() -> [String] {
        var timeouts: [String: Int] = [:]
        for (pid, n) in AXTimeouts.byPid {
            let name = workers[pid]?.name ?? NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)"
            timeouts[name, default: 0] += n
        }
        return stats.lines(axTimeouts: timeouts)
    }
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

// MARK: - Performance figures for `status` (roadmap step 4)

/// How fast the WM itself is, measured live: time in the core on the main thread, time
/// handling each app worker's event there, how long frame writes take to land, and AX calls
/// that timed out. Shown in `status` next to the budgets below, which are first guesses to
/// be tuned against real numbers.
public struct WMStats: Sendable {
    /// One kind of work timed on the main thread.
    public struct Timing: Sendable, Equatable {
        public var count = 0
        public var total: TimeInterval = 0
        public var slowest: TimeInterval = 0
        public var slowestKind = ""

        public var average: TimeInterval { count == 0 ? 0 : total / Double(count) }

        mutating func add(_ seconds: TimeInterval, kind: @autoclosure () -> String) {
            count += 1
            total += seconds
            if seconds > slowest {
                slowest = seconds
                slowestKind = kind()
            }
        }
    }

    /// Frame writes for one app, from `setFrame` to a read-back that matches.
    public struct Frames: Sendable, Equatable {
        /// Writes whose read-back matched the request, which the times are over.
        public var landed = 0
        public var total: TimeInterval = 0
        public var worst: TimeInterval = 0
        /// Writes still not at the request after every re-read: parked windows macOS pushes
        /// up, windows that won't go narrower, apps that are slow to move. Not timed.
        public var short = 0

        public var average: TimeInterval { landed == 0 ? 0 : total / Double(landed) }
    }

    public static let coreAverageBudget: TimeInterval = 0.000_1
    public static let coreSlowestBudget: TimeInterval = 0.005
    public static let eventSlowestBudget: TimeInterval = 0.010
    /// Frames are read back straight after the write, then 80, 280 and 730 ms after it
    /// (`AppWorker.rereadDelays`), so round trips come in those steps: an Electron frame that
    /// lands in 10 ms reads as about 80. Under 500 ms worst means every frame landed by the
    /// second re-read.
    public static let frameAverageBudget: TimeInterval = 0.100
    public static let frameWorstBudget: TimeInterval = 0.500

    /// `WMCore.handle`, by input.
    public var core = Timing()
    /// The adapter's handling of one app worker event on the main thread, core calls included.
    public var events = Timing()
    /// By app name.
    public var frames: [String: Frames] = [:]

    public init() {}

    public mutating func recordCore(_ seconds: TimeInterval, kind: @autoclosure () -> String) {
        core.add(seconds, kind: kind())
    }

    public mutating func recordEvent(_ seconds: TimeInterval, kind: @autoclosure () -> String) {
        events.add(seconds, kind: kind())
    }

    public mutating func recordFrame(app: String, latency: TimeInterval, reachedTarget: Bool) {
        var f = frames[app] ?? Frames()
        if reachedTarget {
            f.landed += 1
            f.total += latency
            f.worst = max(f.worst, latency)
        } else {
            f.short += 1
        }
        frames[app] = f
    }

    /// The `status` lines. `axTimeouts` is by app name.
    public func lines(axTimeouts: [String: Int]) -> [String] {
        var out: [String] = []
        var over: [String] = []
        func check(_ v: TimeInterval, _ budget: TimeInterval, _ what: String) {
            if v > budget { over.append(what) }
        }

        if core.count > 0 {
            out.append("core: \(core.count) inputs, avg \(Self.duration(core.average)), slowest \(Self.duration(core.slowest)) (\(core.slowestKind))")
            check(core.average, Self.coreAverageBudget, "core avg")
            check(core.slowest, Self.coreSlowestBudget, "core slowest")
        }
        if events.count > 0 {
            out.append("app events: \(events.count) handled, slowest \(Self.duration(events.slowest)) (\(events.slowestKind))")
            check(events.slowest, Self.eventSlowestBudget, "app events slowest")
        }

        let landed = frames.values.reduce(0) { $0 + $1.landed }
        let short = frames.values.reduce(0) { $0 + $1.short }
        if landed + short == 0 {
            out.append("frames: none written yet")
        } else {
            var line = "frames: \(landed + short) written"
            if landed > 0 {
                let total = frames.values.reduce(0) { $0 + $1.total }
                let (app, worst) = frames.max { $0.value.worst < $1.value.worst }.map { ($0.key, $0.value.worst) } ?? ("", 0)
                line += ", round trip avg \(Self.duration(total / Double(landed))), worst \(Self.duration(worst)) (\(app))"
                check(total / Double(landed), Self.frameAverageBudget, "frames avg")
                check(worst, Self.frameWorstBudget, "frames worst")
            }
            if short > 0 { line += ", \(short) short of target" }
            out.append(line)
            let slowest = frames.filter { $0.value.landed > 0 }
                .sorted { ($0.value.worst, $0.key) > ($1.value.worst, $1.key) }.prefix(3)
            if !slowest.isEmpty {
                out.append("slowest apps: " + slowest.map { app, f in
                    "\(app) \(f.landed) frame\(f.landed == 1 ? "" : "s"), avg \(Self.duration(f.average)), worst \(Self.duration(f.worst))"
                }.joined(separator: "; "))
            }
        }

        let timeouts = axTimeouts.filter { $0.value > 0 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
        out.append("AX timeouts: " + (timeouts.isEmpty ? "none" : timeouts.map { "\($0.key) \($0.value)" }.joined(separator: ", ")))
        if !timeouts.isEmpty { over.append("AX timeouts") }

        let budgets = "core avg \(Self.duration(Self.coreAverageBudget)), slowest \(Self.duration(Self.coreSlowestBudget)); "
            + "app events \(Self.duration(Self.eventSlowestBudget)); "
            + "frames avg \(Self.duration(Self.frameAverageBudget)), worst \(Self.duration(Self.frameWorstBudget)); AX timeouts 0"
        out.append("budgets: \(budgets): " + (over.isEmpty ? "all met" : "over in " + over.joined(separator: ", ")))
        return out
    }

    /// `850 µs`, `1.9 ms`, `310 ms`, `1.2 s`.
    public static func duration(_ s: TimeInterval) -> String {
        switch s {
        case ..<0.001: "\(Int((s * 1_000_000).rounded())) µs"
        case ..<0.01:
            abs(s * 1000 - (s * 1000).rounded()) < 0.05 ? "\(Int((s * 1000).rounded())) ms" : String(format: "%.1f ms", s * 1000)
        case ..<1: "\(Int((s * 1000).rounded())) ms"
        default: String(format: "%.1f s", s)
        }
    }
}

extension Input {
    /// The case's name, for timing by input in `status`.
    var kindName: String {
        switch self {
        case .syncWindows: "syncWindows"
        case .windowAppeared: "windowAppeared"
        case .windowDisappeared: "windowDisappeared"
        case .windowMinimised: "windowMinimised"
        case .windowRestored: "windowRestored"
        case .fullscreenChanged: "fullscreenChanged"
        case .titleChanged: "titleChanged"
        case .tabSwitched: "tabSwitched"
        case .tabDetached: "tabDetached"
        case .frameReported: "frameReported"
        case .focusChanged: "focusChanged"
        case .pointerMoved: "pointerMoved"
        case .pointerWarped: "pointerWarped"
        case .pointerClicked: "pointerClicked"
        case .tick: "tick"
        case .screensChanged: "screensChanged"
        case .configChanged: "configChanged"
        case .reapply: "reapply"
        case .command(let c): "command \(c)"
        }
    }
}

extension AppEvent {
    var kindName: String {
        switch self {
        case .scanned: "scan"
        case .created: "created"
        case .destroyed: "destroyed"
        case .userFrame: "userFrame"
        case .frameRead: "frameRead"
        case .minimised: "minimised"
        case .appHidden: "appHidden"
        case .title: "title"
        case .refresh(_, let r): "refresh (\(r))"
        }
    }
}
