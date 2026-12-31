import AppKit
import ApplicationServices
import os
import TeaWMCore

/// What an app's worker saw, in the order it saw it. Delivered to the host on the main queue,
/// the same FIFO the input tap's clicks use, so a click always arrives before the focus
/// change it causes (wm-core 8.4).
enum AppEvent {
    /// The answer to `start()` (`.start`) or `scan(generation:)`; nil if AX wouldn't answer.
    case scanned(AppScan?, ScanPurpose)
    /// `AXWindowCreated`, held back briefly until the window has a title (Electron windows
    /// start untitled, and rules only run once). `axWindows` is the app's `AXWindows` at that
    /// moment, for telling a new tab from a new window.
    case created(WindowFacts, axWindows: Set<WindowID>)
    case destroyed(WindowID)
    /// A move or resize teacup didn't ask for (the user dragging, or the app itself).
    case userFrame(WindowID, Rect)
    /// The frame a window has after a `setFrame`, with the exact rect that was requested and
    /// how long it took from `setFrame` to this read-back (`status`).
    case frameRead(WindowID, Rect, requested: Rect, latency: TimeInterval)
    case minimised(WindowID, Bool)
    /// ⌘H or unhide: every window the worker knows of.
    case appHidden(Bool, [WindowID])
    case title(WindowID, String)
    /// A fresh look at the app after something that may have changed its windows' state
    /// (focus or main window, activation, a Space change): every window's facts, for
    /// fullscreen, tabs and missed windows.
    case refresh(AppScan, RefreshReason)
}

enum ScanPurpose: Equatable {
    case start
    case sync(Int)
}

enum RefreshReason: Int, Comparable {
    // Ordered by how much they say about focus: the strongest pending one wins a coalesced
    // refresh.
    case space, deactivated, mainWindow, focusedWindow, activated

    static func < (a: RefreshReason, b: RefreshReason) -> Bool { a.rawValue < b.rawValue }

    /// Whether the refresh reports where the app's focus now is.
    var isFocus: Bool { self >= .mainWindow }
}

/// One app's windows as AX lists them right now.
struct AppScan {
    /// `AXWindows`, every subrole (the core decides what to manage), minus windows still
    /// waiting for a title.
    var windows: [WindowFacts]
    /// Listed too, but the app didn't answer in time when asked about them.
    var unread: Set<WindowID> = []
    var focused: WindowID?
    var main: WindowID?

    var ids: Set<WindowID> { unread.union(windows.map(\.id)) }
}

/// One thread per app (design 2.3), with its own run loop, owning the app's `AXObserver` and
/// making every AX call for it. AX calls are synchronous IPC to the app, so a hung app (a
/// beach-balling Chrome) stalls only its own thread, for at most the messaging timeout per
/// call; the main thread, the input tap and other apps never wait for it. The pattern is
/// AeroSpace's (`MacApp`).
///
/// Everything except `pendingFrames` is touched only on the worker thread.
final class AppWorker: @unchecked Sendable {
    let pid: pid_t
    let bundleID: String?
    let name: String

    typealias Sink = @Sendable (pid_t, AppEvent) -> Void
    private let sink: Sink

    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private let ready = DispatchSemaphore(value: 0)

    // Worker-thread state.
    private let axApp: AXUIElement
    private var observer: AXObserver?
    private var subscribed = false
    private var stopped = false
    private var appHidden = false
    private var tracked: [AXKey: WindowID] = [:]
    private var elements: [WindowID: AXUIElement] = [:]
    /// The last frame requested per window, to recognise our own moves and stale re-reads.
    private var lastRequested: [WindowID: Rect] = [:]
    private var lastWrite: [WindowID: TimeInterval] = [:]
    private var userFramePending: Set<WindowID> = []
    private var userFrameTimer: CFRunLoopTimer?
    /// New windows waiting for a title, with the time they were first seen.
    private var waitingForTitle: [WindowID: TimeInterval] = [:]
    private var titleTimer: CFRunLoopTimer?
    private var refreshPending: RefreshReason?
    private var enhancedUIWasOn = false
    private var enhancedUITimer: CFRunLoopTimer?
    /// `AXFullScreen` as last read, for the cheap re-checks that don't need a whole scan.
    private var lastFullscreen: [WindowID: Bool] = [:]
    /// Window notifications the app didn't let us register for; tried again at the next scan.
    private var unregistered: [AXKey: [String]] = [:]
    /// Windows an app was too slow to describe are read again, a few times at most.
    private var rereadTimer: CFRunLoopTimer?
    private var rereads = 0
    /// Windows `facts` couldn't read since the last scan began.
    private var unreadable: Set<WindowID> = []

    /// A frame request and when `setFrame` queued it, for the round-trip time in `status`.
    private struct FrameJob {
        var rect: Rect
        var queued: TimeInterval
    }

    /// Frame requests not yet written, newest per window (design 2.3: newer requests replace
    /// queued ones). The only state shared with the main thread.
    private let pendingFrames = OSAllocatedUnfairLock(initialState: (frames: [WindowID: FrameJob](), scheduled: false))

    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "party.samtee.TeaWM", category: "ax")

    /// Our own move or resize comes back as a notification; anything within this long of a
    /// write is taken to be ours.
    static let echoWindow: TimeInterval = 0.6
    /// `AXEnhancedUserInterface` goes back on this long after the last write (design 4.8).
    static let enhancedUIRestoreDelay: TimeInterval = 0.25
    /// Re-reads after a write whose read-back doesn't match yet (Chrome and Electron apply
    /// frames asynchronously). Without them a window shrinking from full width would report
    /// its old width, look like a refusal (3.4) and keep its column wide.
    static let rereadDelays: [TimeInterval] = [0.08, 0.2, 0.45]
    /// How long a new untitled window is held back waiting for its title.
    static let titleWait: TimeInterval = 0.5
    /// How long after a timeout an app's windows are read again, and how many times in a row.
    static let rereadDelay: TimeInterval = 1
    static let maxRereads = 5

    /// For an app launched while the WM runs: its first windows are new windows, so they get
    /// the same wait for a title as `AXWindowCreated` ones. Apps found at start-up don't: the
    /// sync takes their windows as they are.
    private let holdUntitled: Bool

    init(app: NSRunningApplication, holdUntitled: Bool, sink: @escaping Sink) {
        self.holdUntitled = holdUntitled
        pid = app.processIdentifier
        bundleID = app.bundleIdentifier
        name = app.localizedName ?? app.bundleIdentifier ?? "pid \(app.processIdentifier)"
        appHidden = app.isHidden
        axApp = AXUIElementCreateApplication(app.processIdentifier)
        self.sink = sink
    }

    // MARK: Lifecycle

    /// Starts the thread, subscribes (retrying while a just-launched app isn't ready for AX),
    /// then reports a `.scanned(_, .start)`.
    func start() {
        let t = Thread { [self] in
            let loop = CFRunLoopGetCurrent()
            // A run loop with no sources returns at once; this holds it until stop().
            let keepAlive = CFRunLoopTimerCreateWithHandler(nil, .greatestFiniteMagnitude, 0, 0, 0) { _ in }
            CFRunLoopAddTimer(loop, keepAlive, .defaultMode)
            runLoop = loop
            ready.signal()
            AXUIElementSetMessagingTimeout(axApp, AX.messagingTimeout)
            subscribe(attempt: 0)
            CFRunLoopRun()
            CFRunLoopTimerInvalidate(keepAlive)
            teardown()
        }
        t.name = "teacup AX \(name)"
        t.qualityOfService = .userInitiated
        thread = t
        t.start()
        ready.wait()
    }

    /// Stops the thread after any work already queued, restoring `AXEnhancedUserInterface`.
    func stop() {
        perform { [self] in
            stopped = true
            restoreEnhancedUI()
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
    }

    private func perform(_ block: @escaping () -> Void) {
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }

    @discardableResult
    private func after(_ delay: TimeInterval, _ block: @escaping () -> Void) -> CFRunLoopTimer? {
        guard let runLoop else { return nil }
        let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + delay, 0, 0, 0) { _ in block() }
        CFRunLoopAddTimer(runLoop, timer, .defaultMode)
        return timer
    }

    private func emit(_ e: AppEvent) { sink(pid, e) }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: Subscribing

    private static let appNotifications = [
        kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
        kAXApplicationHiddenNotification, kAXApplicationShownNotification,
    ]
    private static let windowNotifications = [
        kAXUIElementDestroyedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification,
        kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification, kAXTitleChangedNotification,
    ]
    /// About 5 s of retries: an app is usually ready for AX well within a second of launching.
    private static let subscribeAttempts = 20

    private func subscribe(attempt: Int) {
        guard !stopped else { return }
        if observer == nil {
            var obs: AXObserver?
            if AXObserverCreate(pid, axObserverCallback, &obs) == .success, let obs {
                observer = obs
                CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(obs), .defaultMode)
            }
        }
        var ok = false
        if let observer {
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            ok = true
            for n in Self.appNotifications {
                let err = AXObserverAddNotification(observer, axApp, n as CFString, refcon)
                if err != .success, err != .notificationAlreadyRegistered, n == kAXWindowCreatedNotification {
                    ok = false
                }
            }
        }
        if ok {
            subscribed = true
            if holdUntitled { holdUntitledWindows() }
            emit(.scanned(scan(), .start))
            return
        }
        guard attempt + 1 < Self.subscribeAttempts else {
            Self.log.notice("\(self.name, privacy: .public) (pid \(self.pid)): AX never became ready; its windows aren't managed")
            emit(.scanned(nil, .start))
            return
        }
        after(0.25) { [self] in subscribe(attempt: attempt + 1) }
    }

    /// Starts watching a window, once. Returns its ID.
    @discardableResult
    private func track(_ w: AXUIElement) -> WindowID? {
        let key = AXKey(element: w)
        // Re-read every time: Finder's tabbed window keeps its element while its ID becomes the
        // newly selected tab's, and a stale ID here made closing one window take a tab from
        // another (step 4). Notifications stay registered on the element; only the ID moves.
        guard let id = AXPrivate.windowID(of: w) else { return tracked[key] }
        if let known = tracked[key] {
            if let missed = unregistered[key] { register(w, key, missed) }
            if known == id { return id }
            Self.log.info("\(self.name, privacy: .public): window \(known)'s element is window \(id) now")
            if let e = elements[known], CFEqual(e, w) { elements[known] = nil }
            if let old = elements[id], !CFEqual(old, w) { drop(old) }
            tracked[key] = id
            elements[id] = w
            return id
        }
        // A tab coming back to AX gets a new element with a known ID: replace the old one.
        if let old = elements[id] { drop(old) }
        tracked[key] = id
        elements[id] = w
        register(w, key, Self.windowNotifications)
        return id
    }

    private func drop(_ old: AXUIElement) {
        tracked[AXKey(element: old)] = nil
        unregistered[AXKey(element: old)] = nil
    }

    private func register(_ w: AXUIElement, _ key: AXKey, _ names: [String]) {
        guard let observer else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let failed = names.filter { n in
            switch AXObserverAddNotification(observer, w, n as CFString, refcon) {
            case .success, .notificationAlreadyRegistered, .notificationUnsupported: false
            default: true
            }
        }
        unregistered[key] = failed.isEmpty ? nil : failed
    }

    private func untrack(_ id: WindowID) {
        if let w = elements.removeValue(forKey: id) {
            drop(w)
            if let observer {
                for n in Self.windowNotifications { AXObserverRemoveNotification(observer, w, n as CFString) }
            }
        }
        lastRequested[id] = nil
        lastWrite[id] = nil
        waitingForTitle[id] = nil
        lastFullscreen[id] = nil
    }

    private func teardown() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        tracked = [:]
        unregistered = [:]
        elements = [:]
    }

    // MARK: Reading

    /// Nil if it isn't a window, or if the app was too slow to say: guessing would leave the
    /// window unmanaged or floating for good, so it's read again shortly instead.
    private func facts(_ w: AXUIElement, id: WindowID) -> WindowFacts? {
        // Once more straight away: a busy app usually answers the second time.
        for _ in 0 ..< 2 {
            do {
                let f = try AX.facts(w, id: id, pid: pid, bundleID: bundleID, appHidden: appHidden)
                if let f { lastFullscreen[id] = f.isFullscreen }
                return f
            } catch {}
        }
        unreadable.insert(id)
        scheduleReread()
        return nil
    }

    private func scheduleReread() {
        guard rereadTimer == nil, rereads < Self.maxRereads else { return }
        rereads += 1
        rereadTimer = after(Self.rereadDelay) { [self] in
            rereadTimer = nil
            requestRefresh(.space)
        }
    }

    /// `AXWindows` as facts; nil if the app didn't answer.
    private func scan() -> AppScan? {
        guard let windows = AX.elements(axApp, kAXWindowsAttribute) else { return nil }
        unreadable = []
        var out: [WindowFacts] = []
        for w in windows {
            guard let id = track(w), waitingForTitle[id] == nil, let f = facts(w, id: id) else { continue }
            out.append(f)
        }
        let focused = AX.element(axApp, kAXFocusedWindowAttribute).flatMap { AXPrivate.windowID(of: $0) }
        let main = AX.element(axApp, kAXMainWindowAttribute).flatMap { AXPrivate.windowID(of: $0) }
        if unreadable.isEmpty { rereads = 0 }
        return AppScan(windows: out, unread: unreadable, focused: focused, main: main)
    }

    private func axWindowIDs() -> Set<WindowID> {
        Set((AX.elements(axApp, kAXWindowsAttribute) ?? []).compactMap { AXPrivate.windowID(of: $0) })
    }

    /// For a full re-sync (wake, display changes): `.scanned(_, .sync(generation))`.
    func scan(generation: Int) {
        perform { [self] in emit(.scanned(subscribed ? scan() : nil, .sync(generation))) }
    }

    /// Re-reads everything after activation, deactivation or a Space change (spike 3: entering
    /// fullscreen fires nothing on the window, so `AXFullScreen` is re-read on these).
    func refresh(_ reason: RefreshReason) {
        perform { [self] in requestRefresh(reason) }
    }

    /// Reads only `AXFullScreen` of the windows already seen, and asks for a whole re-read if
    /// one changed. Cheap enough to poll while a window is fullscreen: leaving fullscreen may
    /// fire nothing the other re-reads hang on (design 4.4).
    func recheckFullscreen() {
        perform { [self] in
            guard subscribed, !stopped else { return }
            for (id, w) in elements where lastFullscreen[id] != nil {
                if let now = AX.bool(w, AX.fullScreen), now != lastFullscreen[id] {
                    Self.log.info("\(self.name, privacy: .public): window \(id) fullscreen \(now ? "on" : "off", privacy: .public), seen by a re-check")
                    requestRefresh(.space)
                    return
                }
            }
        }
    }

    /// Coalesces: focused and main window changes come in pairs, often with an activation.
    private func requestRefresh(_ reason: RefreshReason) {
        guard subscribed else { return }
        if let pending = refreshPending {
            refreshPending = max(pending, reason)
            return
        }
        refreshPending = reason
        perform { [self] in
            guard let reason = refreshPending else { return }
            refreshPending = nil
            if let s = scan() {
                emit(.refresh(s, reason))
            } else if !unreadable.isEmpty {
                scheduleReread() // still not answering
            }
        }
    }

    // MARK: Notifications (worker thread)

    fileprivate func handle(_ notification: String, _ element: AXUIElement) {
        guard !stopped else { return }
        switch notification {
        case kAXWindowCreatedNotification:
            windowCreated(element)
        case kAXUIElementDestroyedNotification:
            guard let id = tracked[AXKey(element: element)] else { return }
            Self.log.info("\(self.name, privacy: .public): AX destroyed window \(id)")
            let wasWaiting = waitingForTitle[id] != nil
            untrack(id)
            // Never reported, so nothing to take back.
            if !wasWaiting { emit(.destroyed(id)) }
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            guard let id = tracked[AXKey(element: element)] else { return }
            userMoved(id)
        case kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification:
            guard let id = tracked[AXKey(element: element)], waitingForTitle[id] == nil else { return }
            emit(.minimised(id, notification == kAXWindowMiniaturizedNotification))
        case kAXTitleChangedNotification:
            guard let id = tracked[AXKey(element: element)] else { return }
            if waitingForTitle[id] != nil {
                releaseTitled(force: false)
            } else if let t = AX.string(element, kAXTitleAttribute) {
                emit(.title(id, t))
            }
        case kAXFocusedWindowChangedNotification:
            requestRefresh(.focusedWindow)
        case kAXMainWindowChangedNotification:
            requestRefresh(.mainWindow)
        case kAXApplicationHiddenNotification, kAXApplicationShownNotification:
            appHidden = notification == kAXApplicationHiddenNotification
            var ids = Array(elements.keys).filter { waitingForTitle[$0] == nil }
            // Unhiding doesn't bring back windows that were in the Dock before ⌘H.
            if !appHidden { ids = ids.filter { id in elements[id].map { AX.bool($0, kAXMinimizedAttribute) != true } ?? false } }
            emit(.appHidden(appHidden, ids))
        default:
            break
        }
    }

    private func windowCreated(_ w: AXUIElement) {
        guard let id = track(w), let f = facts(w, id: id) else { return }
        // Rules run once, when a window appears, and an Electron window (T3 Code) has no
        // title yet at this point, so a title rule would never match. Hold standard windows
        // back until they have one, or for half a second.
        if f.title.isEmpty, f.subrole == WindowFacts.standardSubrole {
            waitingForTitle[id] = Self.now()
            scheduleTitleCheck()
            return
        }
        emit(.created(f, axWindows: axWindowIDs()))
    }

    /// Standard windows with no title yet wait for one, as in `windowCreated`.
    private func holdUntitledWindows() {
        for w in AX.elements(axApp, kAXWindowsAttribute) ?? [] {
            guard let id = track(w), AX.string(w, kAXSubroleAttribute) == WindowFacts.standardSubrole,
                  (AX.string(w, kAXTitleAttribute) ?? "").isEmpty else { continue }
            waitingForTitle[id] = Self.now()
        }
        if !waitingForTitle.isEmpty { scheduleTitleCheck() }
    }

    private func scheduleTitleCheck() {
        guard titleTimer == nil else { return }
        titleTimer = after(0.05) { [self] in
            titleTimer = nil
            releaseTitled(force: false)
            if !waitingForTitle.isEmpty { scheduleTitleCheck() }
        }
    }

    /// Reports held-back windows that now have a title, or have waited long enough.
    private func releaseTitled(force: Bool) {
        let now = Self.now()
        for (id, since) in waitingForTitle {
            guard let w = elements[id], let f = facts(w, id: id) else {
                waitingForTitle[id] = nil
                continue
            }
            guard force || !f.title.isEmpty || now - since >= Self.titleWait else { continue }
            waitingForTitle[id] = nil
            emit(.created(f, axWindows: axWindowIDs()))
        }
    }

    private func userMoved(_ id: WindowID) {
        if let t = lastWrite[id], Self.now() - t < Self.echoWindow { return }
        // Drags send a stream of these: read once they settle a little.
        userFramePending.insert(id)
        guard userFrameTimer == nil else { return }
        scheduleUserFrameRead()
    }

    private func scheduleUserFrameRead() {
        userFrameTimer = after(0.08) { [self] in
            userFrameTimer = nil
            guard !userFramePending.isEmpty else { return }
            // Read only once the mouse is up: a tiled window is snapped back after a drag,
            // and moving it while the button is still down would fight the drag.
            if CGEventSource.buttonState(.combinedSessionState, button: .left) {
                scheduleUserFrameRead()
                return
            }
            let ids = userFramePending
            userFramePending = []
            var fullscreenFlipped = false
            for id in ids {
                guard let w = elements[id], let r = AX.frame(w) else { continue }
                // Entering or leaving native fullscreen resizes the window; that may be the only
                // sign of it (spike 3).
                if let was = lastFullscreen[id], let now = AX.bool(w, AX.fullScreen), now != was {
                    Self.log.info("\(self.name, privacy: .public): window \(id) fullscreen \(now ? "on" : "off", privacy: .public), seen on a resize")
                    fullscreenFlipped = true
                }
                // The late echo of our own write, from an app that applies frames slowly.
                if let req = lastRequested[id], r.isClose(to: req) { continue }
                // It's where you put it now, so going back to the frame we asked for isn't an echo.
                lastRequested[id] = nil
                emit(.userFrame(id, r))
            }
            if fullscreenFlipped { requestRefresh(.space) }
        }
    }

    // MARK: Writing

    /// Queues a frame. A newer request for the same window replaces a queued one.
    func setFrame(_ id: WindowID, _ rect: Rect) {
        let job = FrameJob(rect: rect, queued: Self.now())
        let schedule = pendingFrames.withLock { s -> Bool in
            s.frames[id] = job
            if s.scheduled { return false }
            s.scheduled = true
            return true
        }
        if schedule { perform { [self] in drainFrames() } }
    }

    private func drainFrames() {
        let jobs = pendingFrames.withLock { s -> [WindowID: FrameJob] in
            let f = s.frames
            s.frames = [:]
            s.scheduled = false
            return f
        }
        guard !jobs.isEmpty, !stopped else { return }
        disableEnhancedUI()
        for id in jobs.keys.sorted() {
            write(id, jobs[id]!)
        }
        scheduleEnhancedUIRestore()
    }

    private func element(for id: WindowID) -> AXUIElement? {
        if let w = elements[id] { return w }
        // A tab that came forward, or a window we haven't been told about: look again.
        for w in AX.elements(axApp, kAXWindowsAttribute) ?? [] where track(w) == id { return w }
        return nil
    }

    private func write(_ id: WindowID, _ job: FrameJob) {
        let rect = job.rect
        guard let w = element(for: id) else { return }
        lastRequested[id] = rect
        lastWrite[id] = Self.now()
        let size = CGSize(width: rect.width, height: rect.height)
        // Size, position, size (design 4.8, AeroSpace #143): the first size lets a window that
        // is growing fit where it's going, the second fixes a size macOS clamped against the
        // old position.
        AX.setSize(w, size)
        AX.setPosition(w, CGPoint(x: rect.x, y: rect.y))
        AX.setSize(w, size)
        readBack(id, rect, since: job.queued, attempt: 0)
    }

    private func readBack(_ id: WindowID, _ requested: Rect, since: TimeInterval, attempt: Int) {
        // Superseded by a newer request (queued or written): its own read-back will report.
        guard lastRequested[id] == requested, pendingFrames.withLock({ $0.frames[id] == nil }),
              let w = elements[id], let r = AX.frame(w) else { return }
        if r.isClose(to: requested) || attempt >= Self.rereadDelays.count {
            emit(.frameRead(id, r, requested: requested, latency: Self.now() - since))
            return
        }
        after(Self.rereadDelays[attempt]) { [self] in readBack(id, requested, since: since, attempt: attempt + 1) }
    }

    /// Writes frames now, for quit and turning the WM off: the caller blocks (with a deadline)
    /// on `done`. No read-backs; nothing will be listening.
    func setFramesNow(_ frames: [WindowID: Rect], done: DispatchSemaphore) {
        pendingFrames.withLock { $0.frames = [:] }
        perform { [self] in
            disableEnhancedUI()
            for (id, rect) in frames.sorted(by: { $0.key < $1.key }) {
                guard let w = element(for: id) else { continue }
                lastWrite[id] = Self.now()
                lastRequested[id] = rect
                let size = CGSize(width: rect.width, height: rect.height)
                AX.setSize(w, size)
                AX.setPosition(w, CGPoint(x: rect.x, y: rect.y))
                AX.setSize(w, size)
            }
            restoreEnhancedUI()
            done.signal()
        }
    }

    // MARK: AXEnhancedUserInterface (design 4.8)

    /// The "enhanced UI" assistive mode makes Chrome and Electron animate and re-layout on
    /// every frame change, which turns a frame write into hundreds of milliseconds. Every
    /// serious WM switches it off around writes.
    private func disableEnhancedUI() {
        if let t = enhancedUITimer {
            CFRunLoopTimerInvalidate(t)
            enhancedUITimer = nil
        }
        guard !enhancedUIWasOn, AX.bool(axApp, AX.enhancedUserInterface) == true else { return }
        enhancedUIWasOn = true
        AX.set(axApp, AX.enhancedUserInterface, false)
    }

    private func scheduleEnhancedUIRestore() {
        guard enhancedUIWasOn else { return }
        enhancedUITimer = after(Self.enhancedUIRestoreDelay) { [self] in
            enhancedUITimer = nil
            restoreEnhancedUI()
        }
    }

    private func restoreEnhancedUI() {
        if let t = enhancedUITimer {
            CFRunLoopTimerInvalidate(t)
            enhancedUITimer = nil
        }
        guard enhancedUIWasOn else { return }
        enhancedUIWasOn = false
        AX.set(axApp, AX.enhancedUserInterface, true)
    }

    // MARK: Focus and raising

    /// Spike 3's `ax` method: `AXRaise`, `AXMain`, then the app's `AXFrontmost`. It also brings
    /// a native-fullscreen window's Space forward, which `NSRunningApplication.activate()` did
    /// only half the time. Skipped if it's no longer `isWanted` by the time a slow app gets to it.
    func focus(_ id: WindowID, isWanted: @escaping @Sendable () -> Bool, done: @escaping @Sendable () -> Void) {
        perform { [self] in
            if !isWanted() {
                Self.log.info("focus: \(id) in \(self.name, privacy: .public) came too late; focus has moved on")
            } else if let w = element(for: id) {
                AX.perform(w, kAXRaiseAction)
                AX.set(w, kAXMainAttribute, true)
                AX.set(axApp, kAXFrontmostAttribute, true)
            } else {
                Self.log.debug("focus: no AX window \(id) in \(self.name, privacy: .public)")
            }
            done()
        }
    }

    func raise(_ id: WindowID, done: @escaping @Sendable () -> Void) {
        perform { [self] in
            if let w = element(for: id) { AX.perform(w, kAXRaiseAction) }
            done()
        }
    }
}

private func axObserverCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
                                _ refcon: UnsafeMutableRawPointer?)
{
    guard let refcon else { return }
    Unmanaged<AppWorker>.fromOpaque(refcon).takeUnretainedValue().handle(notification as String, element)
}
