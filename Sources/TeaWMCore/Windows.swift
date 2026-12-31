import Foundation

// Window lifecycle: appearing (rules, home workspaces, auto-float), closing, minimising,
// native fullscreen, tabs and frame read-back.

extension WMCore {
    // MARK: - Appearing

    mutating func windowAppeared(_ f: WindowFacts, time: TimeInterval) {
        if let o = owner(of: f.id) {
            // Already known (a late notification, or a re-read): just refresh its state.
            update(o, from: f, focus: true)
            return
        }
        adopt(f, takeFocus: true)
        // macOS focused it before telling us it exists: handle that focus change now, so both
        // orders end the same way (a window homed elsewhere takes you along).
        if let u = unknownFocus, u.id == f.id, time - u.time <= Self.focusEchoWindow {
            unknownFocus = nil
            externalFocus(f.id, time: time)
        }
    }

    /// The rule actions for a window, merged in order (later rules win field by field).
    struct RuleOutcome {
        var matched = false
        var subroleOptIn = false
        var layout: RuleLayout?
        var sticky: Bool?
        var workspace: Int?
        var nativeFullscreen: NativeFullscreenPolicy?
    }

    func evaluateRules(_ f: WindowFacts) -> RuleOutcome {
        var out = RuleOutcome()
        for rule in config.effectiveRules where rule.matches(f) {
            out.matched = true
            if rule.subrole != nil { out.subroleOptIn = true }
            if let v = rule.layout { out.layout = v }
            if let v = rule.sticky { out.sticky = v }
            if let v = rule.workspace { out.workspace = v }
            if let v = rule.nativeFullscreen { out.nativeFullscreen = v }
        }
        return out
    }

    /// Takes a window we haven't seen into the layout (3.2, 3.6, 3.7).
    /// - Parameter takeFocus: true for a new window; false for windows found by a sync,
    ///   which must not shuffle focus around at startup.
    mutating func adopt(_ f: WindowFacts, takeFocus: Bool) {
        let rules = evaluateRules(f)
        // Only standard windows are managed (spike 3: fullscreen transitions, "press Esc"
        // bubbles, tooltips and drag images are all non-standard and short-lived). A rule
        // naming the subrole is the way to opt one in.
        guard f.subrole == WindowFacts.standardSubrole || rules.subroleOptIn else { return }

        var w = ManagedWindow(facts: f)
        w.fullscreenPolicy = rules.nativeFullscreen ?? .placeholder
        w.isSticky = rules.sticky ?? false
        // Sticky implies floating: a tiled window can't be in every strip at once.
        w.isFloating = w.isSticky || rules.layout == .float
            || (rules.layout == nil && (!f.isResizable || f.subrole != WindowFacts.standardSubrole))
        // A new window joins the current workspace. One a sync finds joins the workspace shown
        // on the display it's on (design 4.6): with one display, the current one.
        let here = !takeFocus && screens.count > 1 ? (workspace(holding: f.frame) ?? currentWorkspace) : currentWorkspace

        // Home workspace, once per window (3.7). The same-app exception covers native tabs
        // that arrive as windows and apps you deliberately moved; sticky windows are never homed.
        var target = here
        if !w.isSticky, let home = rules.workspace, (1 ... Self.workspaceCount).contains(home),
           !handled.contains(f.key), !appHasWindow(f, on: here) {
            target = home
        }
        if w.isSticky {
            // PiP windows keep the spot their app chose (usually a corner) rather than being
            // centred over your work.
            w.floatFrame = f.frame
        } else if w.isFloating, let s = screen(for: target) {
            w.floatFrame = centred(f.frame.size, on: s)
        }
        handled.insert(f.key)
        windows[f.id] = w
        if lastLossTime != nil { arrivedSinceLoss.insert(f.id) }

        if w.isSticky {
            sticky.append(f.id)
        } else if w.isFloating {
            withWorkspace(target) { $0.floating.append(f.id) }
        } else {
            // A new window opens right of the focused column (3.2). Windows found by a sync
            // go on the end instead, so a startup scan keeps the order it found them in.
            insertColumn(newColumn([f.id]), into: target, at: takeFocus ? nil : ws(target).columns.count)
        }

        if takeFocus {
            if target == currentWorkspace {
                setFocus(f.id, reason: .newWindow)
            } else {
                // It would have taken focus there; you find it focused when you switch.
                remember(f.id, on: target, onlyIfNone: false)
            }
        } else {
            remember(f.id, on: w.isSticky ? currentWorkspace : target, onlyIfNone: true)
        }

        // A sync finding a window already fullscreen leaves focus alone: at startup the saved
        // focus wins, and raising its Space would be a surprise.
        if f.isFullscreen { fullscreenChanged(f.id, true, focus: takeFocus) }
        if f.isMinimised { minimise(f.id, time: nil) }
    }

    /// Whether the app already has a window on workspace `n`, by bundle ID or, without one,
    /// by process.
    func appHasWindow(_ f: WindowFacts, on n: Int) -> Bool {
        let w = ws(n)
        let ids = w.columns.flatMap(\.windows) + w.floating
        return ids.contains { id in
            guard let o = windows[id] else { return false }
            if let b = f.bundleID, let ob = o.bundleID { return b == ob }
            return o.pid == f.pid
        }
    }

    /// Brings a known window's state in line with freshly read facts.
    /// - Parameter focus: whether a window found fullscreen counts as focused (a re-read after
    ///   an event), or not (a sync).
    mutating func update(_ id: WindowID, from f: WindowFacts, focus: Bool) {
        guard let w = windows[id] else { return }
        windows[id]?.title = f.title
        if f.isFullscreen != w.isFullscreen { fullscreenChanged(id, f.isFullscreen, focus: focus) }
        if f.isMinimised, !w.isHidden { minimise(id, time: nil) }
        if !f.isMinimised, w.isHidden { restore(id) }
    }

    // MARK: - Columns and the hybrid rule (3.2)

    func newColumn(_ ids: [WindowID]) -> Column {
        switch config.newColumnWidth {
        case .auto: Column(windows: ids, width: .fraction(0.5), source: .auto)
        case .fraction(let f): Column(windows: ids, width: .fraction(f), source: .auto)
        }
    }

    /// Inserts a column right of the workspace's active column (at the end if it has none),
    /// or at `index`, then runs the hybrid rule. Returns where it went.
    @discardableResult
    mutating func insertColumn(_ col: Column, into n: Int, at index: Int? = nil) -> Int {
        let i = min(index ?? activeColumn(on: n).map { $0 + 1 } ?? ws(n).columns.count, ws(n).columns.count)
        withWorkspace(n) { $0.columns.insert(col, at: i) }
        applyAutoRule(n, inserted: i)
        return i
    }

    /// The hybrid sizing rule, run whenever a workspace's column count changes: on open
    /// (`inserted`) and on close. Only `auto` widths are touched, so your own always win.
    /// It counts columns, not windows: a stacked column is one.
    mutating func applyAutoRule(_ n: Int, inserted: Int?) {
        guard case .auto = config.newColumnWidth else { return }
        withWorkspace(n) { ws in
            switch (ws.columns.count, inserted) {
            case (1, _):
                if ws.columns[0].source == .auto { ws.columns[0].setWidth(.full, .auto) }
            case (2, _):
                for i in ws.columns.indices where ws.columns[i].source == .auto {
                    ws.columns[i].setWidth(.fraction(0.5), .auto)
                }
            case (_, let i?):
                if ws.columns[i].source == .auto { ws.columns[i].setWidth(.fraction(0.5), .auto) }
            default:
                break
            }
        }
    }

    /// Takes a window out of its column; the column goes too if that leaves it empty.
    /// Returns where it was and the column's width (and the one `toggle-full-width` goes back
    /// to), for minimised windows to come back to.
    @discardableResult
    mutating func removeFromStrip(_ id: WindowID) -> (workspace: Int, column: Int, width: SavedWidth, previous: SavedWidth?, columnRemoved: Bool)? {
        guard case .tiled(let n, let c, let r)? = locate(id) else { return nil }
        let width = ws(n).columns[c].saved, previous = ws(n).columns[c].previous
        var removed = false
        withWorkspace(n) { ws in
            ws.columns[c].windows.remove(at: r)
            if ws.columns[c].windows.isEmpty {
                ws.columns.remove(at: c)
                removed = true
            } else {
                // The active window stays the active one when a window above it goes.
                if r < ws.columns[c].activeRow { ws.columns[c].activeRow -= 1 }
                ws.columns[c].activeRow = min(ws.columns[c].activeRow, ws.columns[c].windows.count - 1)
                ws.columns[c].forcedWidth = nil
            }
        }
        if removed {
            pullBack(workspace: n)
            applyAutoRule(n, inserted: nil)
        }
        return (n, c, width, previous, removed)
    }

    // MARK: - Closing

    mutating func windowDisappeared(_ id: WindowID, time: TimeInterval) {
        guard let o = owner(of: id) else { return }
        // A tab closing: the group lives on. If it was the selected tab, macOS selects
        // another and reports it with `tabSwitched`; until then the last-seen tab stands in.
        if o != id {
            windows[o]?.tabs.removeAll { $0 == id }
            return
        }
        if let next = windows[o]?.tabs.last {
            rename(o, to: next)
            windows[next]?.tabs.removeAll { $0 == o }
            return
        }
        forget(id, time: time)
    }

    /// Arms the close rule (4.3): a window just closed, was minimised or hidden here.
    mutating func noteLoss(_ time: TimeInterval) {
        lastLossTime = time
        arrivedSinceLoss = []
    }

    /// Removes a window entirely and repairs focus (4.3).
    /// - Parameter time: when it closed; arms the close rule. Nil for windows a sync found gone.
    mutating func forget(_ id: WindowID, time: TimeInterval?) {
        guard let w = windows[id] else { return }
        let n = workspaceOf(id) ?? currentWorkspace
        let wasFocused = focusedWindow(on: n) == id
        var near: (column: Int, columnRemoved: Bool)?

        switch locate(id) {
        case .tiled?:
            if let r = removeFromStrip(id) { near = (r.column, r.columnRemoved) }
        case .floating(let m)?:
            withWorkspace(m) { $0.floating.removeAll { $0 == id } }
        case .sticky?:
            sticky.removeAll { $0 == id }
        case .away(let m)?:
            withWorkspace(m) { $0.away.removeAll { $0.id == id } }
        case nil:
            break
        }
        windows[id] = nil
        sent[id] = nil
        handled.remove(w.key)
        forgetFocus(id)
        arrivedSinceLoss.remove(id)
        if hover?.window == id { hover = nil }

        if let time, n == currentWorkspace { noteLoss(time) }
        if wasFocused { refocus(after: n, near: near) }
    }

    /// Picks the next focus on workspace `n` after its focused window went (4.3, confirmed):
    /// the previously focused window there, else the column to the left, else the one to the
    /// right. Nothing if it's empty; focus never leaves the workspace.
    mutating func refocus(after n: Int, near: (column: Int, columnRemoved: Bool)?) {
        var next = focusedWindow(on: n)
        if next == nil, let near {
            let cols = ws(n).columns
            // A stacked column that lost a window is still "this" column; try it first.
            let candidates = near.columnRemoved ? [near.column - 1, near.column] : [near.column, near.column - 1, near.column + 1]
            for c in candidates where cols.indices.contains(c) {
                next = cols[c].windows[min(cols[c].activeRow, cols[c].windows.count - 1)]
                break
            }
        }
        if next == nil { next = ws(n).floating.last { !(windows[$0]?.isAway ?? true) } }
        if let next {
            if n == currentWorkspace {
                setFocus(next, reason: .windowGone)
            } else {
                remember(next, on: n, onlyIfNone: false)
            }
        } else if n == currentWorkspace {
            step.reason = .windowGone
        }
    }

    // MARK: - Minimised and hidden (4.5)

    /// - Parameter time: arms the close rule (⌘H and minimising make macOS activate another
    ///   app too). Nil when a sync or a new window reports it already minimised.
    mutating func minimise(_ id: WindowID, time: TimeInterval?) {
        guard let o = owner(of: id), let w = windows[o], !w.isHidden else { return }
        let wasAway = w.isAway
        windows[o]?.isHidden = true
        if !wasAway { moveAway(o, time: time) }
    }

    mutating func restore(_ id: WindowID) {
        guard let o = owner(of: id), windows[o]?.isHidden == true else { return }
        windows[o]?.isHidden = false
        if !(windows[o]?.isAway ?? true) { comeBack(o) }
    }

    /// Takes a window out of the strip or floating layer, remembering where it was.
    mutating func moveAway(_ id: WindowID, time: TimeInterval?) {
        guard let w = windows[id] else { return }
        if w.isSticky {
            // Sticky windows stay in the sticky list; layout skips them while away.
            let was = wasFocused(id, on: currentWorkspace)
            forgetFocus(id)
            if let time { noteLoss(time) }
            if was { refocus(after: currentWorkspace, near: nil) }
            return
        }
        let n = workspaceOf(id) ?? currentWorkspace
        let wasFocused = wasFocused(id, on: n)
        var near: (column: Int, columnRemoved: Bool)?
        let entry: AwayEntry
        if w.isFloating {
            withWorkspace(n) { $0.floating.removeAll { $0 == id } }
            entry = AwayEntry(id: id, column: 0, width: SavedWidth(.fraction(0.5), .auto), wasFloating: true)
        } else {
            guard let r = removeFromStrip(id) else { return }
            near = (r.column, r.columnRemoved)
            entry = AwayEntry(id: id, column: r.column, width: r.width, previous: r.previous, wasFloating: false)
        }
        withWorkspace(n) { $0.away.append(entry) }
        forgetFocus(id)
        if let time, n == currentWorkspace { noteLoss(time) }
        if wasFocused { refocus(after: n, near: near) }
    }

    /// Whether `id` was workspace `n`'s focus. Asked after its away flag is already set, when
    /// `focusedWindow` would skip it.
    func wasFocused(_ id: WindowID, on n: Int) -> Bool {
        ws(n).focusHistory.first { $0 == id || isFocusable($0, on: n) } == id
    }

    /// Puts a window back where it was before it went away: its old column index, as its own
    /// column with its old width.
    mutating func comeBack(_ id: WindowID) {
        guard case .away(let n)? = locate(id), let entry = ws(n).away.first(where: { $0.id == id }) else { return }
        withWorkspace(n) { $0.away.removeAll { $0.id == id } }
        if entry.wasFloating {
            if let s = screen(for: n) { bringFloatBack(id, to: s) }
            withWorkspace(n) { $0.floating.append(id) }
        } else {
            var col = Column(windows: [id], width: entry.width.spec, source: entry.width.source)
            col.previous = entry.previous
            insertColumn(col, into: n, at: entry.column)
        }
        remember(id, on: n, onlyIfNone: true)
    }

    // MARK: - Native fullscreen (4.4)

    /// - Parameter focus: whether a window entering fullscreen counts as focused, since you
    ///   just made it fullscreen. Not for windows a sync finds already fullscreen.
    mutating func fullscreenChanged(_ id: WindowID, _ on: Bool, focus: Bool = true) {
        guard let o = owner(of: id), let w = windows[o], w.isFullscreen != on else { return }
        windows[o]?.isFullscreen = on
        sent[o] = nil
        if w.fullscreenPolicy == .ignore {
            if on, !w.isHidden {
                // Focus here moves on to a neighbour, but macOS has just put you on the
                // window's own Space: focusing or raising anything now would pull you back.
                // Not for a sync, whose own focus (startup) goes ahead as usual.
                moveAway(o, time: nil)
                if focus { step.keepMacOSFocus = true }
            }
            if !on, !w.isHidden { comeBack(o) }
            return
        }
        // Placeholder: the column stays as an empty slot (layout skips the window), and the
        // window counts as focused on its workspace, since you just made it fullscreen.
        if on, focus {
            if workspaceOf(o) == currentWorkspace || w.isSticky {
                setFocus(o, reason: .external)
            } else if let n = workspaceOf(o), isShown(n) {
                // On another display: you just made it fullscreen there.
                focusAnywhere(o, reason: .external)
            } else if let n = workspaceOf(o) {
                remember(o, on: n, onlyIfNone: false)
            }
        }
    }

    // MARK: - Tabs (4.5, spike 4)

    /// Renames a managed window to another ID of its tab group (or a new one), everywhere.
    mutating func rename(_ old: WindowID, to new: WindowID) {
        guard old != new, var w = windows.removeValue(forKey: old) else { return }
        w.tabs.removeAll { $0 == new }
        w.tabs.append(old)
        w.id = new
        windows[new] = w
        func swap(_ id: WindowID) -> WindowID { id == old ? new : id }
        for i in workspaces.indices {
            for c in workspaces[i].columns.indices {
                workspaces[i].columns[c].windows = workspaces[i].columns[c].windows.map(swap)
            }
            workspaces[i].floating = workspaces[i].floating.map(swap)
            workspaces[i].focusHistory = workspaces[i].focusHistory.map(swap)
            for a in workspaces[i].away.indices where workspaces[i].away[a].id == old {
                workspaces[i].away[a].id = new
            }
        }
        sticky = sticky.map(swap)
        // The new tab sits exactly where the old one was, so the frame carries over.
        if let r = sent.removeValue(forKey: old) { sent[new] = r }
        if hover?.window == old { hover?.window = new }
    }

    mutating func tabSwitched(_ f: WindowFacts, time: TimeInterval) {
        if let o = owner(of: f.id) {
            rename(o, to: f.id)
            windows[f.id]?.title = f.title
            return
        }
        // An unknown ID with the frame of a window of the same app on the current workspace
        // is a background tab coming forward. Compared with the last frame read back, or the
        // one we sent if none was; both are where the tab group really is.
        let candidates = ([currentWorkspace] + shown.values.filter { $0 != currentWorkspace }.sorted()).flatMap { n in
            ws(n).columns.flatMap(\.windows) + ws(n).floating
        } + sticky
        let match = candidates.first { id in
            guard let w = windows[id], w.pid == f.pid, !w.isAway, !w.isFullscreen,
                  let r = w.reportedFrame ?? sent[id] else { return false }
            return r.isClose(to: f.frame)
        }
        if let match {
            rename(match, to: f.id)
            windows[f.id]?.title = f.title
            handled.insert(f.key)
        } else {
            adopt(f, takeFocus: true)
        }
    }

    mutating func tabDetached(_ f: WindowFacts) {
        guard var g = owner(of: f.id), let group = windows[g] else {
            adopt(f, takeFocus: true)
            return
        }
        if g == f.id {
            // The selected tab left: another one stands in until `tabSwitched` says which.
            guard let next = group.tabs.last else { return } // not in a group: nothing to detach
            rename(g, to: next)
            g = next
        }
        windows[g]?.tabs.removeAll { $0 == f.id }

        var w = ManagedWindow(facts: f)
        w.fullscreenPolicy = group.fullscreenPolicy
        windows[f.id] = w
        handled.insert(f.key)
        switch locate(g) {
        case .tiled(let n, let c, _)?:
            insertColumn(newColumn([f.id]), into: n, at: c + 1)
            if n == currentWorkspace { setFocus(f.id, reason: .newWindow) } else { remember(f.id, on: n, onlyIfNone: false) }
        case .floating(let n)?:
            windows[f.id]?.isFloating = true
            windows[f.id]?.floatFrame = f.frame
            withWorkspace(n) { $0.floating.append(f.id) }
            if n == currentWorkspace { setFocus(f.id, reason: .newWindow) }
        default:
            // A sticky or minimised group: the tab becomes an ordinary new window.
            windows[f.id] = nil
            adopt(f, takeFocus: true)
        }
    }

    // MARK: - Frame read-back (3.4)

    mutating func frameReported(_ id: WindowID, _ r: Rect, requested: Rect?) {
        guard let o = owner(of: id), let w = windows[o] else { return }
        // A read-back of a request that has since been replaced says nothing about now.
        if let requested, requested != sent[o] { return }
        windows[o]?.reportedFrame = r
        // Fullscreen windows are screen-sized; minimised ones are wherever macOS keeps them.
        guard !w.isFullscreen, !w.isAway else { return }

        switch locate(o) {
        case .floating(let n)? where isShown(n):
            adoptFloatFrame(o, r)
        case .sticky?:
            adoptFloatFrame(o, r)
        case .tiled(let n, let c, _)?:
            // The user moved or resized it: put it back in its column, unless it was dropped
            // on another display, in which case it joins the workspace shown there.
            if requested == nil {
                guard isShown(n) else { return }
                if let target = workspace(holding: r), target != n {
                    moveWindow(o, to: target, reason: .click)
                } else {
                    // Forget the frame last sent, so finish sends the column's frame again.
                    sent[o] = nil
                }
                return
            }
            // Too wide for its column: the window keeps its size, left-aligned, and the
            // column takes its real width so neighbours don't overlap it (3.4). Only a
            // read-back of the current request counts: a user resize of a tiled window
            // doesn't change the layout.
            guard let target = sent[o], r.width > target.width + 1 else { return }
            withWorkspace(n) { $0.columns[c].forcedWidth = r.width.rounded() }
            // The window is already that wide where it is: don't send it the same frame.
            if let now = targetFrames[o], now.isClose(to: r) { sent[o] = now }
        default:
            // Parked floating windows report their parking spot, not where they float.
            break
        }
    }

    private mutating func adoptFloatFrame(_ id: WindowID, _ r: Rect) {
        // A late read-back of the parking move, arriving after switching back: not a place
        // anyone would drag a window to, so not where it floats. With more than one display,
        // parking spots are on any edge (and a real frame may lie right of this display).
        if screens.count > 1 {
            if Displays.isSliverEverywhere(r, in: screens, sliver: config.parkingSliver) { return }
        } else if let s = screen(for: currentWorkspace), r.minX >= s.frame.maxX - config.parkingSliver - 1 {
            return
        }
        // The read-back of our own request (or the user dragging it): remember it, and record
        // it as sent so it isn't pushed back.
        windows[id]?.floatFrame = r
        sent[id] = r
    }
}
