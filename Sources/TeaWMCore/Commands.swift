import Foundation

// Commands (design 4.1): key bindings, CLI and swipes all end up here.

extension WMCore {
    mutating func run(_ command: Command, time: TimeInterval) {
        step.followFocused = true
        switch command {
        case .focus(let d): focus(d)
        case .swap(let d): swap(d)
        case .centre:
            if let (n, c, _) = focusedTile() { centre(workspace: n, column: c) }
        case .cycleWidth: cycleWidth()
        case .toggleFullWidth: toggleWidth(.full)
        case .fillScreen: toggleWidth(.fill)
        case .toggleFloat: toggleFloat()
        case .consume: consume()
        case .expel: expel()
        case .workspace(let n): switchTo(n, reason: .command)
        case .moveToWorkspace(let n): moveFocused(to: n)
        case .workspacePrevious:
            if let p = previousWorkspace { switchTo(p, reason: .command) }
        case .workspaceNext:
            if let n = neighbourWorkspace(+1) { switchTo(n, reason: .command) }
        case .workspacePrev:
            if let n = neighbourWorkspace(-1) { switchTo(n, reason: .command) }
        case .focusWindow(let id): focusWindow(id)
        case .toggleSticky: toggleSticky()
        case .focusDisplay(let d): focusDisplay(d)
        case .moveToDisplay(let d): moveToDisplay(d)
        }
    }

    /// The focused window's place in the strip, if it's tiled.
    func focusedTile() -> (workspace: Int, column: Int, row: Int)? {
        guard let f = focusedWindow, case .tiled(let n, let c, let r)? = locate(f) else { return nil }
        return (n, c, r)
    }

    // MARK: - Focus and swap

    mutating func focus(_ d: Direction) {
        let n = currentWorkspace
        let cols = ws(n).columns
        guard let f = focusedWindow, case .tiled(_, let c, let r)? = locate(f) else {
            // From a floating window (or none), any direction goes back to the strip's active
            // column, or its first if none has had focus yet.
            if let c = activeColumn(on: n) ?? cols.indices.first { focusColumn(c) }
            return
        }
        switch d {
        case .left where c > 0: focusColumn(c - 1)
        case .right where c + 1 < cols.count: focusColumn(c + 1)
        case .up where r > 0: setFocus(cols[c].windows[r - 1], reason: .command)
        case .down where r + 1 < cols[c].windows.count: setFocus(cols[c].windows[r + 1], reason: .command)
        default: break // at an edge: no wrapping
        }
    }

    /// Focuses a column at the row it was last focused at.
    mutating func focusColumn(_ c: Int) {
        let col = ws(currentWorkspace).columns[c]
        setFocus(col.windows[min(col.activeRow, col.windows.count - 1)], reason: .command)
    }

    mutating func swap(_ d: Direction) {
        guard let (n, c, r) = focusedTile() else { return }
        let id = ws(n).columns[c].windows[r]
        withWorkspace(n) { ws in
            switch d {
            case .left where c > 0: ws.columns.swapAt(c, c - 1)
            case .right where c + 1 < ws.columns.count: ws.columns.swapAt(c, c + 1)
            case .up where r > 0:
                ws.columns[c].windows.swapAt(r, r - 1)
                ws.columns[c].activeRow = r - 1
            case .down where r + 1 < ws.columns[c].windows.count:
                ws.columns[c].windows.swapAt(r, r + 1)
                ws.columns[c].activeRow = r + 1
            default: break
            }
        }
        setFocus(id, reason: .command)
    }

    // MARK: - Widths (3.1)

    mutating func cycleWidth() {
        guard let (n, c, _) = focusedTile() else { return }
        let presets = config.widthPresets.sorted()
        guard let first = presets.first else { return }
        var next = first
        if case .fraction(let f) = ws(n).columns[c].width {
            next = presets.first { $0 > f + 0.001 } ?? first
        }
        withWorkspace(n) { $0.columns[c].setWidth(.fraction(next), .user) }
    }

    /// `toggle-full-width` and `fill-screen`: switch to `spec`, or back to the width (and
    /// whoever set it) from before.
    mutating func toggleWidth(_ spec: WidthSpec) {
        guard let (n, c, _) = focusedTile() else { return }
        withWorkspace(n) { ws in
            var col = ws.columns[c]
            if col.width == spec {
                let back = col.previous ?? SavedWidth(.fraction(0.5), .user)
                col.setWidth(back.spec, back.source)
                col.previous = nil
            } else {
                // Going from full width to fill (or back) keeps the width from before either.
                let isWhole = col.width == .full || col.width == .fill
                if !isWhole || col.previous == nil { col.previous = col.saved }
                col.setWidth(spec, .user)
            }
            ws.columns[c] = col
        }
    }

    // MARK: - Floating and sticky (3.6)

    mutating func toggleFloat() {
        guard let f = focusedWindow, let w = windows[f], !w.isFullscreen else { return }
        let n = currentWorkspace
        switch locate(f) {
        case .tiled?:
            removeFromStrip(f)
            windows[f]?.isFloating = true
            placeFloat(f, on: n)
            withWorkspace(n) { $0.floating.append(f) }
        case .floating?, .sticky?:
            sticky.removeAll { $0 == f }
            withWorkspace(n) { $0.floating.removeAll { $0 == f } }
            windows[f]?.isFloating = false
            windows[f]?.isSticky = false
            insertColumn(newColumn([f]), into: n)
        default:
            return
        }
        setFocus(f, reason: .command)
    }

    /// Gives a tiled window about to float a frame: where it last floated (brought onto this
    /// display if the one it was on has gone), else centred.
    mutating func placeFloat(_ id: WindowID, on n: Int) {
        guard let w = windows[id], let s = screen(for: n) else { return }
        let frame = w.floatFrame ?? centred(w.naturalSize, on: s)
        windows[id]?.floatFrame = frame
        bringFloatBack(id, to: s)
    }

    mutating func toggleSticky() {
        guard let f = focusedWindow, let w = windows[f], !w.isFullscreen else { return }
        let n = currentWorkspace
        if w.isSticky {
            sticky.removeAll { $0 == f }
            windows[f]?.isSticky = false
            withWorkspace(n) { $0.floating.append(f) }
        } else {
            // Sticky windows float: a tiled one can't be in every strip.
            if case .tiled? = locate(f) {
                removeFromStrip(f)
                placeFloat(f, on: n)
            }
            withWorkspace(n) { $0.floating.removeAll { $0 == f } }
            windows[f]?.isFloating = true
            windows[f]?.isSticky = true
            sticky.append(f)
        }
        setFocus(f, reason: .command)
    }

    // MARK: - Stacking

    /// Pulls the next column's first window into the bottom of this one. Focus stays.
    mutating func consume() {
        guard let (n, c, r) = focusedTile(), c + 1 < ws(n).columns.count else { return }
        let id = ws(n).columns[c].windows[r]
        let moved = ws(n).columns[c + 1].windows[0]
        removeFromStrip(moved)
        // `removeFromStrip` may have removed the column on our right, never ours.
        withWorkspace(n) { ws in
            ws.columns[c].windows.append(moved)
            ws.columns[c].forcedWidth = nil
        }
        setFocus(id, reason: .command)
    }

    /// Pops the focused window out of its stacked column into a new column on its right.
    mutating func expel() {
        guard let (n, c, r) = focusedTile(), ws(n).columns[c].windows.count > 1 else { return }
        let id = ws(n).columns[c].windows[r]
        withWorkspace(n) { ws in
            ws.columns[c].windows.remove(at: r)
            ws.columns[c].activeRow = min(ws.columns[c].activeRow, ws.columns[c].windows.count - 1)
            ws.columns[c].forcedWidth = nil
        }
        insertColumn(newColumn([id]), into: n, at: c + 1)
        setFocus(id, reason: .command)
    }

    // MARK: - Workspaces (3.5)

    /// Next or previous by number among the workspaces on the focused display, skipping empty
    /// ones and stopping at the ends unless configured otherwise (4.2). On the main display
    /// that's 1–9 and any extra display's waiting there; an extra display has only its own,
    /// so there's nowhere to go (4.6).
    func neighbourWorkspace(_ delta: Int) -> Int? {
        let here = ws(currentWorkspace).display
        let order = workspaces.filter { $0.display == here }.map(\.number)
        guard var i = order.firstIndex(of: currentWorkspace) else { return nil }
        for _ in 1 ..< max(order.count, 1) {
            i += delta
            if !order.indices.contains(i) {
                guard config.wrap else { return nil }
                i = i < 0 ? order.count - 1 : 0
            }
            let n = order[i]
            if !config.skipEmpty || !ws(n).isEmpty { return n }
        }
        return nil
    }

    mutating func moveFocused(to target: Int) {
        guard hasWorkspace(target), target != currentWorkspace,
              let f = focusedWindow, let w = windows[f], !w.isSticky else { return }
        moveWindow(f, to: target, reason: .command)
    }

    /// Moves `id` to workspace `target`: a lone tiled window takes its column (and width)
    /// along, a stacked one gets a new column, and a floating one just changes workspace.
    /// `followMovedWindow` switches to the target and focuses the window; otherwise the
    /// window keeps focus on the target for when you go there, and the source picks another.
    mutating func moveWindow(_ id: WindowID, to target: Int, reason: FocusReason) {
        guard hasWorkspace(target), let w = windows[id], !w.isSticky,
              let n = workspaceOf(id), n != target else { return }
        let focusedHere = focusedWindow == id
        let wasSourceFocus = wasFocused(id, on: n)
        var near: (column: Int, columnRemoved: Bool)?
        switch locate(id) {
        case .tiled(_, let c, _)?:
            // A lone window takes its column (and width) along; a stacked one gets a new column.
            var col = ws(n).columns[c].windows.count == 1 ? ws(n).columns[c] : newColumn([id])
            col.windows = [id]
            col.activeRow = 0
            col.forcedWidth = nil
            if let r = removeFromStrip(id) { near = (r.column, r.columnRemoved) }
            insertColumn(col, into: target)
        case .floating?:
            withWorkspace(n) { $0.floating.removeAll { $0 == id } }
            withWorkspace(target) { $0.floating.append(id) }
        default:
            return
        }
        forgetFocus(id)
        // Whether or not you follow the window: the source needs a focus to come back to.
        if wasSourceFocus { refocus(after: n, near: near) }
        if target == currentWorkspace {
            // Dragged onto the workspace you're on (from another display): focus it, like a click.
            setFocus(id, reason: reason)
            if !focusedHere { step.refocus = true }
        } else {
            remember(id, on: target, onlyIfNone: false)
            if config.followMovedWindow {
                switchTo(target, reason: reason)
                setFocus(id, reason: reason)
                if !focusedHere { step.refocus = true }
            }
        }
        // A floating window going to a workspace on another display goes there too, as does the
        // place a tiled one goes back to when it floats again.
        if screens.count > 1, let m = workspaceOf(id), let from = screen(for: n), let to = screen(for: m),
           let frame = windows[id]?.floatFrame, Displays.holder(of: frame, in: screens)?.key != to.key {
            carryFloat(id, from: from, to: to, oldScreens: screens)
        }
    }

    /// `focus-window ID`: switch to its workspace and focus it. Minimised windows can't be
    /// focused from here (the adapter would have to restore them first). Focus is sent even
    /// when it's already the focused window: the menu's Fullscreen entry uses this to bring a
    /// fullscreen window's Space back after you left it some other way.
    mutating func focusWindow(_ id: WindowID) {
        guard let o = owner(of: id), let w = windows[o], !w.isAway else { return }
        if let n = workspaceOf(o), n != currentWorkspace { switchTo(n, reason: .command) }
        setFocus(o, reason: .command)
        step.refocus = true
    }
}
