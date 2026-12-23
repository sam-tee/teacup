import Foundation

/// The pure window manager (design 2.3): workspaces, columns, windows, rules and focus as
/// value types, driven as `(state, input) → (new state, [effect])`.
///
///     var wm = WMCore(config: config, screens: screens, snapshot: saved)
///     let effects = wm.handle(.command(.focus(.left)), at: now)
///
/// Every input goes through the same tail (`finish`): the auto-size rule and scrolling have
/// already run, then the whole layout is computed and diffed against the frames last *sent*
/// (never against what was read back), so one input gives at most one frame per window and
/// only for windows whose target moved. Focus, raising, the pointer warp and the save follow.
///
/// This target must not import AppKit, ApplicationServices, CoreGraphics or a teacup module
/// (scripts/check-imports.sh). It has no clock and no threads: time arrives with each input.
public struct WMCore: Sendable {
    /// The main display's numbered workspaces, 1–9 (design 3.5). Each other display has one
    /// of its own, numbered from 10 (`firstDisplayWorkspace`), so there can be more.
    public static let workspaceCount = 9
    /// The number of the first extra display's own workspace.
    static let firstDisplayWorkspace = workspaceCount + 1
    /// How long a focus request of ours can come back as a "focus changed" event. Within this,
    /// an older request arriving after a newer one is stale and ignored (fast key repeat).
    static let focusEchoWindow: TimeInterval = 1.0

    public internal(set) var config: WMConfig
    public internal(set) var screens: [Screen]
    public internal(set) var currentWorkspace = 1
    public internal(set) var previousWorkspace: Int?

    var windows: [WindowID: ManagedWindow] = [:]
    /// In order of number: 1–9, then the extra displays' own, which can leave gaps (numbers
    /// never change while a workspace lives).
    var workspaces: [Workspace]
    /// The workspace each display shows, by `Screen.key` (design 4.6). Every connected display
    /// shows one, the current workspace is one of them, and the rest (all on the main display)
    /// are hidden and parked.
    var shown: [String: Int] = [:]
    /// Counts `show` calls, for `Workspace.lastShown`.
    var showCount = 0
    /// Sticky windows (always floating), bottom to top. On every workspace (3.6).
    var sticky: [WindowID] = []
    var handled: Set<WindowKey> = []
    /// The frame last sent for each window. A missing entry means "send it again".
    var sent: [WindowID: Rect] = [:]
    var lastSaved: WMSnapshot
    /// When a window last closed or was minimised on the current workspace (close rule, 4.3).
    var lastLossTime: TimeInterval?
    /// Windows that appeared since then: the longer, no-input close rule never applies to
    /// them, since an app opening a window and focusing it is no quitting app's doing.
    var arrivedSinceLoss: Set<WindowID> = []
    var focusRequests: [FocusRequest] = []
    var hover: Hover?
    /// The window hover focused, while it keeps focus: partly visible, and left where it is
    /// until a click or a command says otherwise (3.3).
    var hoverHeld: WindowID?
    var warpPoint: Point?
    var pendingRestore: WMSnapshot?
    /// An external focus change to a window we hadn't heard of yet: macOS often focuses a new
    /// window before `AXWindowCreated` arrives. Replayed when it appears.
    var unknownFocus: FocusRequest?
    var hasSynced = false
    /// Scratch for the input being handled.
    var step = Step()
    /// Pointer moves, warps, ticks and title changes that changed nothing skip laying out
    /// every window and building the snapshot (they arrive at up to 60 Hz). The effects are
    /// the same either way; tests turn this off to check that.
    public var skipsIdleWork = true

    struct FocusRequest: Sendable {
        var id: WindowID
        var time: TimeInterval
    }

    struct Hover: Sendable {
        var window: WindowID
        var point: Point
        var since: TimeInterval
    }

    struct Step: Sendable {
        /// Why focus moved during this input, if it did.
        var reason: FocusReason?
        /// Emit a focus effect even if the focused window didn't change (close rule).
        var refocus = false
        var tick: TimeInterval?
        /// Don't scroll the focused column into view (hover: it's already visible).
        var noScroll = false
        /// A command ran: if it moved the focused window, lazy mouse follows focus applies
        /// even though focus stayed put (a swap leaves the pointer over the neighbour).
        var followFocused = false
        /// macOS's focus is already where it should be and must stay there: a window just went
        /// native fullscreen with the `ignore` policy. Focusing, clearing focus, raising or
        /// warping now would pull you back off its Space.
        var keepMacOSFocus = false
    }

    /// - Parameters:
    ///   - screens: the displays, the main one first. Workspaces 1–9 are on the main display,
    ///     which starts on 1, and each other display gets a workspace of its own, numbered
    ///     from 10 (design 4.6).
    ///   - snapshot: the saved layout. Applied by the first `syncWindows`, which says which
    ///     of its windows still exist.
    public init(config: WMConfig = WMConfig(), screens: [Screen], snapshot: WMSnapshot? = nil) {
        self.config = config
        self.screens = screens
        let main = screens.first?.key ?? ""
        workspaces = (1 ... Self.workspaceCount).map { Workspace(number: $0, display: main) }
        pendingRestore = snapshot
        lastSaved = WMSnapshot(version: WMSnapshot.currentVersion, current: 1, previous: nil,
                               workspaces: [], sticky: [], handled: [])
        placeWorkspaces()
        repairShown()
        lastSaved = self.snapshot()
    }

    // MARK: - The one entry point

    /// Applies one input at time `time` (seconds, any monotonic clock the adapter likes, as
    /// long as it's the same one throughout) and returns what the adapter must do.
    public mutating func handle(_ input: Input, at time: TimeInterval) -> [Effect] {
        // Until the first sync has restored the saved layout, window events would place windows
        // the restore then can't (and a save would overwrite the file with a near-empty
        // layout). The sync lists every window anyway.
        if pendingRestore != nil, !hasSynced {
            switch input {
            case .syncWindows: break
            case .screensChanged(let s): screensChanged(s); return []
            case .configChanged(let c): configChanged(c); return []
            default: return []
            }
        }
        let focusBefore = focusedWindow
        let workspaceBefore = currentWorkspace
        step = Step()
        switch input {
        case .command, .pointerClicked: hoverHeld = nil
        default: break
        }
        focusRequests.removeAll { time - $0.time > Self.focusEchoWindow }

        switch input {
        case .syncWindows(let list, let focused): sync(list, focused: focused, time: time)
        case .windowAppeared(let f): windowAppeared(f, time: time)
        case .windowDisappeared(let id): windowDisappeared(id, time: time)
        case .windowMinimised(let id): minimise(id, time: time)
        case .windowRestored(let id): restore(id)
        case .fullscreenChanged(let id, let on): fullscreenChanged(id, on)
        case .titleChanged(let id, let title):
            if let o = owner(of: id) { windows[o]?.title = title }
        case .tabSwitched(let f): tabSwitched(f, time: time)
        case .tabDetached(let f): tabDetached(f)
        case .frameReported(let id, let r, let requested): frameReported(id, r, requested: requested)
        case .focusChanged(let id, let lastInput): externalFocus(id, lastInput: lastInput, time: time)
        case .pointerMoved(let p): pointerMoved(p, time: time)
        case .pointerWarped(let p):
            warpPoint = p
            hover = nil
        case .pointerClicked(let p): pointerClicked(p)
        case .tick: tick(time)
        case .screensChanged(let s): screensChanged(s)
        case .configChanged(let c):
            configChanged(c)
            if !c.focusFollowsMouse { hover = nil }
        case .reapply: sent = [:]
        case .command(let c): run(c, time: time)
        }
        // An extra display's workspace waiting on the main display goes once it's left empty.
        pruneWorkspaces()

        let offsetBefore = ws(currentWorkspace).viewOffset
        scrollFocusedIntoView()
        if skipsIdleWork, Self.isIdleKind(input), step.reason == nil, !step.refocus,
           currentWorkspace == workspaceBefore, ws(currentWorkspace).viewOffset == offsetBefore {
            // Nothing that frames or the snapshot depend on changed: the handlers of these
            // inputs touch only the hover state, unless they focus a window, which sets a
            // reason. After every full `finish`, `sent` equals the targets and `lastSaved` the
            // snapshot, so the full tail would find no difference either.
            return step.tick.map { [.requestTick(at: $0)] } ?? []
        }
        return finish(focusBefore: focusBefore, workspaceBefore: workspaceBefore, time: time)
    }

    /// Inputs that usually change nothing but the hover state or a title.
    private static func isIdleKind(_ input: Input) -> Bool {
        switch input {
        case .pointerMoved, .pointerWarped, .tick, .titleChanged: true
        default: false
        }
    }

    /// Scrolls the focused column into view (3.1). Idempotent when it's already visible, and
    /// partly visible columns that aren't focused are never touched. Not after hover focus,
    /// nor while hover holds a partly visible column (3.3).
    private mutating func scrollFocusedIntoView() {
        if hoverHeld != focusedWindow { hoverHeld = nil }
        if !step.noScroll, let f = focusedWindow, f != hoverHeld, case .tiled(let n, let c, _)? = locate(f), n == currentWorkspace {
            ensureVisible(workspace: n, column: c)
        }
    }

    private mutating func finish(focusBefore: WindowID?, workspaceBefore: Int, time: TimeInterval) -> [Effect] {

        var effects: [Effect] = []
        let targets = targetFrames
        let sentBefore = sent
        var framesChanged = false
        for id in targets.keys.sorted() {
            let r = targets[id]!
            if sent[id] != r {
                effects.append(.setFrame(id, r))
                sent[id] = r
                framesChanged = true
            }
        }
        // Windows with no target (minimised, fullscreen, gone) get theirs re-sent when they
        // come back, because macOS will have moved them meanwhile.
        sent = sent.filter { targets[$0.key] != nil }

        let focusAfter = focusedWindow
        var focusedByUs: WindowID?
        var warp: Effect?
        // A workspace switch re-focuses even an unchanged window (one you moved and followed,
        // or a sticky one): it's somewhere else now.
        if step.keepMacOSFocus {
            // The model's focus moved on, but macOS's stays on the fullscreen window.
            if focusAfter != focusBefore { hover = nil }
        } else if focusAfter != focusBefore || step.refocus || currentWorkspace != workspaceBefore {
            let reason = step.reason ?? .command
            if let f = focusAfter {
                let fullscreen = windows[f]?.isFullscreen ?? false
                // External changes and clicks have already focused the window.
                if step.refocus || (reason != .external && reason != .click) {
                    effects.append(.focus(f, raiseFullscreen: fullscreen))
                    focusRequests.append(FocusRequest(id: f, time: time))
                    focusedByUs = f
                }
                if config.mouseFollowsFocus != .off, !fullscreen,
                   reason != .hover, reason != .click, reason != .startup, let r = targets[f] {
                    warp = .warpPointer(f, frame: r, reason: reason, onlyIfOutside: config.mouseFollowsFocus == .lazy)
                }
            } else {
                effects.append(.clearFocus)
                // An empty workspace on another display: the pointer goes there, so the next
                // nudge of the mouse doesn't hover focus back to where you were.
                if config.mouseFollowsFocus != .off, reason == .command, let s = screen(for: currentWorkspace),
                   screen(for: workspaceBefore)?.key != s.key {
                    warp = .warpPointerToDisplay(s.id, frame: s.frame, onlyIfOutside: config.mouseFollowsFocus == .lazy)
                }
            }
            if reason != .hover { hover = nil }
        } else if step.followFocused, config.mouseFollowsFocus != .off, let f = focusAfter,
                  windows[f]?.isFullscreen != true, let r = targets[f], sentBefore[f] != r {
            warp = .warpPointer(f, frame: r, reason: .command, onlyIfOutside: config.mouseFollowsFocus == .lazy)
            hover = nil
        }

        // Floating windows stay on top by being raised after every layout or focus change (3.6).
        let fullscreenFocused = focusAfter.flatMap { windows[$0]?.isFullscreen } ?? false
        if framesChanged || focusedByUs != nil || currentWorkspace != workspaceBefore, !fullscreenFocused, !step.keepMacOSFocus {
            let order = raiseOrder()
            if !order.isEmpty, order != [focusedByUs] { effects.append(.raiseFloating(order)) }
        }

        if let warp { effects.append(warp) }
        if let t = step.tick { effects.append(.requestTick(at: t)) }

        let snap = snapshot()
        if snap != lastSaved {
            lastSaved = snap
            effects.append(.save(snap))
        }
        return effects
    }

    // MARK: - Locating windows

    enum Location: Equatable {
        case tiled(workspace: Int, column: Int, row: Int)
        case floating(workspace: Int)
        case sticky
        /// Minimised, or fullscreen with the `ignore` policy.
        case away(workspace: Int)
    }

    func locate(_ id: WindowID) -> Location? {
        if sticky.contains(id) { return .sticky }
        for ws in workspaces {
            if let (c, r) = ws.columnIndex(of: id) { return .tiled(workspace: ws.number, column: c, row: r) }
            if ws.floating.contains(id) { return .floating(workspace: ws.number) }
            if ws.away.contains(where: { $0.id == id }) { return .away(workspace: ws.number) }
        }
        return nil
    }

    /// The workspace a window belongs to; nil for sticky and unknown windows.
    func workspaceOf(_ id: WindowID) -> Int? {
        switch locate(id) {
        case .tiled(let n, _, _), .floating(let n), .away(let n): n
        case .sticky, nil: nil
        }
    }

    /// The managed window an ID belongs to: itself, or the tab group holding it.
    func owner(of id: WindowID) -> WindowID? {
        if windows[id] != nil { return id }
        return windows.values.first { $0.tabs.contains(id) }?.id
    }

    /// Workspace `n`. One that doesn't exist (any more) reads as empty, on the main display.
    func ws(_ n: Int) -> Workspace {
        workspaces.first { $0.number == n } ?? Workspace(number: n, display: screens.first?.key ?? "")
    }

    /// Whether workspace `n` exists: 1–9 always, an extra display's while it lives.
    func hasWorkspace(_ n: Int) -> Bool { workspaces.contains { $0.number == n } }

    /// A reload.
    mutating func configChanged(_ c: WMConfig) {
        config = c
    }

    /// Changes workspace `n`. On one that doesn't exist, `body` gets a scratch copy.
    mutating func withWorkspace<T>(_ n: Int, _ body: (inout Workspace) -> T) -> T {
        if let i = workspaces.firstIndex(where: { $0.number == n }) { return body(&workspaces[i]) }
        var scratch = ws(n)
        return body(&scratch)
    }

    // MARK: - Focus state

    /// The focused window: the current workspace's most recently focused window that is
    /// still there. Nil when the workspace is empty.
    public var focusedWindow: WindowID? { focusedWindow(on: currentWorkspace) }

    func focusedWindow(on n: Int) -> WindowID? {
        ws(n).focusHistory.first { isFocusable($0, on: n) }
    }

    func isFocusable(_ id: WindowID, on n: Int) -> Bool {
        guard let w = windows[id], !w.isAway else { return false }
        if w.isSticky { return n == currentWorkspace }
        return workspaceOf(id) == n
    }

    /// Makes `id` the focused window of its workspace (the current one for sticky windows).
    mutating func setFocus(_ id: WindowID, reason: FocusReason) {
        let n = workspaceOf(id) ?? currentWorkspace
        withWorkspace(n) { ws in
            ws.focusHistory.removeAll { $0 == id }
            ws.focusHistory.insert(id, at: 0)
            if let (c, r) = ws.columnIndex(of: id) { ws.columns[c].activeRow = r }
        }
        if n == currentWorkspace { step.reason = reason }
    }

    /// Records `id` as its workspace's focus without making it the current one (a window
    /// homed to another workspace).
    mutating func remember(_ id: WindowID, on n: Int, onlyIfNone: Bool) {
        withWorkspace(n) { ws in
            if onlyIfNone, !ws.focusHistory.isEmpty { return }
            ws.focusHistory.removeAll { $0 == id }
            ws.focusHistory.insert(id, at: 0)
        }
    }

    mutating func forgetFocus(_ id: WindowID) {
        for i in workspaces.indices { workspaces[i].focusHistory.removeAll { $0 == id } }
    }

    /// The column new windows open next to: the one holding the most recently focused tiled
    /// window (also when a floating window has focus).
    func activeColumn(on n: Int) -> Int? {
        let w = ws(n)
        for id in w.focusHistory {
            if let (c, _) = w.columnIndex(of: id) { return c }
        }
        return nil
    }

    // MARK: - Switching workspaces

    /// A workspace shown on another display stays there and focus moves to it. A hidden one
    /// is shown on its own display, which is the main one (design 4.6).
    mutating func switchTo(_ n: Int, reason: FocusReason) {
        guard n != currentWorkspace, hasWorkspace(n) else { return }
        if !isShown(n) { show(n, on: ws(n).display) }
        previousWorkspace = currentWorkspace
        currentWorkspace = n
        step.reason = reason
        hover = nil
    }
}
