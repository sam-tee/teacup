import Foundation

// Saving and restoring the layout (design 4.9), the startup sync, and the queries the CLI
// prints as JSON.

extension WMCore {
    // MARK: - Snapshot

    func ref(_ id: WindowID) -> WindowRef {
        let w = windows[id]
        return WindowRef(id: id, pid: w?.pid ?? 0, tabs: w?.tabs ?? [])
    }

    /// The layout as saved: workspaces, columns, widths, floating frames, focus and the
    /// handled-window set. `handle` emits it in a `save` effect whenever it changes.
    public func snapshot() -> WMSnapshot {
        // Which workspace each display shows only matters with more than one: a one-display
        // file reads as before (but for the extra displays' workspaces waiting there).
        let several = screens.count > 1
        let spaces = workspaces.map { w in
            WorkspaceSnapshot(
                number: w.number,
                columns: w.columns.map { c in
                    ColumnSnapshot(windows: c.windows.map(ref), activeRow: c.activeRow, width: c.saved, previous: c.previous)
                },
                viewOffset: w.viewOffset,
                focusHistory: w.focusHistory.compactMap { windows[$0]?.key },
                floating: w.floating.map { FloatingSnapshot(window: ref($0), frame: windows[$0]?.floatFrame) },
                minimised: w.away.map {
                    AwaySnapshot(window: ref($0.id), column: $0.column, width: $0.width, previous: $0.previous,
                                 wasFloating: $0.wasFloating, frame: windows[$0.id]?.floatFrame)
                },
                shown: several && isShown(w.number) ? true : nil,
                home: w.home
            )
        }
        return WMSnapshot(version: WMSnapshot.currentVersion, current: currentWorkspace, previous: previousWorkspace,
                          workspaces: spaces,
                          sticky: sticky.map { FloatingSnapshot(window: ref($0), frame: windows[$0]?.floatFrame) },
                          handled: handled.sorted())
    }

    // MARK: - Sync and restore

    mutating func sync(_ list: [WindowFacts], focused: WindowID?, time: TimeInterval) {
        let first = !hasSynced
        hasSynced = true
        if first, let snap = pendingRestore { restoreLayout(snap, live: list) }
        pendingRestore = nil
        let restoredFocus = first ? focusedWindow : nil

        // Forget what's gone. A tab group lives on if any of its tabs is still listed.
        let listed = Set(list.map(\.id))
        for id in windows.keys.sorted() where !listed.contains(id) {
            if let tab = windows[id]?.tabs.last(where: listed.contains) {
                rename(id, to: tab)
            } else {
                forget(id, time: nil)
            }
        }
        for f in list {
            if let o = owner(of: f.id) {
                if o != f.id { rename(o, to: f.id) }
                update(f.id, from: f, focus: false)
            } else {
                adopt(f, takeFocus: false)
            }
        }
        // Keys of windows that no longer exist can never come back (IDs aren't reused until
        // a reboot, and then the pid differs).
        let live = Set(windows.values.flatMap { w in ([w.id] + w.tabs).map { WindowKey(id: $0, pid: w.pid) } })
        handled = handled.intersection(live)

        if first {
            // Without a saved focus, start where macOS has focus.
            if restoredFocus == nil, let f = focused, let o = owner(of: f), let w = windows[o], !w.isAway {
                if let n = workspaceOf(o) { switchTo(n, reason: .startup) }
                setFocus(o, reason: .startup)
            }
            // Take the windows back: focus the current workspace's window either way.
            step.reason = .startup
            step.refocus = focusedWindow != nil
        }
    }

    /// Rebuilds the saved layout from the windows that still exist, matched by window ID and
    /// pid. Matched windows skip the rules and the "new column" placement entirely.
    mutating func restoreLayout(_ snap: WMSnapshot, live: [WindowFacts]) {
        guard snap.version == WMSnapshot.currentVersion else { return }
        // The extra displays' own workspaces (10 and up) come back as saved, with their
        // numbers, in place of those made for the displays connected now, which are empty
        // before the first sync. Displays without one get theirs in `restoreDisplays`.
        workspaces.removeAll { $0.home != nil }
        let main = screens.first?.key ?? ""
        for s in snap.workspaces where s.number >= Self.firstDisplayWorkspace && !hasWorkspace(s.number) {
            guard let home = s.home, !workspaces.contains(where: { $0.home == home }) else { continue }
            let at = workspaces.firstIndex { $0.number > s.number } ?? workspaces.endIndex
            workspaces.insert(Workspace(number: s.number, display: main, home: home), at: at)
        }
        var byKey: [WindowKey: WindowFacts] = [:]
        for f in live { byKey[f.key] = f }

        /// Creates the record for a saved window if any of its IDs is live, under the live ID.
        func take(_ r: WindowRef) -> WindowID? {
            let ids = [r.id] + r.tabs
            guard let liveID = ids.first(where: { byKey[WindowKey(id: $0, pid: r.pid)] != nil }),
                  windows[liveID] == nil, let f = byKey[WindowKey(id: liveID, pid: r.pid)] else { return nil }
            var w = ManagedWindow(facts: f)
            w.tabs = ids.filter { $0 != liveID }
            w.fullscreenPolicy = evaluateRules(f).nativeFullscreen ?? .placeholder
            windows[liveID] = w
            return liveID
        }

        // Saved key → live ID, for the focus histories (which can name sticky windows).
        var idsByKey: [WindowKey: WindowID] = [:]
        for fs in snap.sticky {
            guard let id = take(fs.window) else { continue }
            idsByKey[fs.window.key] = id
            windows[id]?.isFloating = true
            windows[id]?.isSticky = true
            windows[id]?.floatFrame = fs.frame
            sticky.append(id)
        }
        for s in snap.workspaces where hasWorkspace(s.number) {
            for r in s.columns.flatMap(\.windows) + s.floating.map(\.window) + s.minimised.map(\.window) {
                if let id = take(r) { idsByKey[r.key] = id }
            }
        }

        // Each window goes in one place, even if a damaged file names it twice.
        var placed: Set<WindowID> = Set(sticky)
        func claim(_ key: WindowKey) -> WindowID? {
            guard let id = idsByKey[key], placed.insert(id).inserted else { return nil }
            return id
        }

        for s in snap.workspaces where hasWorkspace(s.number) {
            let n = s.number
            var columns: [Column] = []
            for cs in s.columns {
                let ids = cs.windows.compactMap { claim($0.key) }
                guard !ids.isEmpty else { continue }
                var col = Column(windows: ids, width: cs.width.spec, source: cs.width.source)
                col.previous = cs.previous
                col.activeRow = min(max(cs.activeRow, 0), ids.count - 1)
                columns.append(col)
            }
            var floating: [WindowID] = []
            for fs in s.floating {
                guard let id = claim(fs.window.key) else { continue }
                windows[id]?.isFloating = true
                windows[id]?.floatFrame = fs.frame
                floating.append(id)
            }
            var away: [AwayEntry] = []
            for a in s.minimised {
                guard let id = claim(a.window.key) else { continue }
                windows[id]?.isHidden = true // `update` brings it back if it isn't any more
                windows[id]?.isFloating = a.wasFloating
                windows[id]?.floatFrame = a.frame
                away.append(AwayEntry(id: id, column: a.column, width: a.width, previous: a.previous, wasFloating: a.wasFloating))
            }
            withWorkspace(n) { ws in
                ws.columns = columns
                ws.floating = floating
                ws.away = away
                ws.viewOffset = s.viewOffset
                ws.focusHistory = s.focusHistory.compactMap { idsByKey[$0] }
            }
        }
        // Records `take` made for windows a damaged file named twice and that never got a place.
        for id in windows.keys where locate(id) == nil { windows[id] = nil }
        if hasWorkspace(snap.current) { currentWorkspace = snap.current }
        previousWorkspace = snap.previous.flatMap { hasWorkspace($0) ? $0 : nil }
        restoreDisplays(snap)
        // A floating window saved on a display that isn't here now.
        for w in workspaces {
            guard let s = screen(for: w.number) else { continue }
            for id in w.floating { bringFloatBack(id, to: s) }
        }
        if let s = screen(for: currentWorkspace) {
            for id in sticky { bringFloatBack(id, to: s) }
        }
        handled = Set(snap.handled)
        for id in windows.keys { if let k = windows[id]?.key { handled.insert(k) } }
    }

    /// Which workspace each display showed. An extra display that isn't connected now
    /// counts as unplugged: its workspace waits on the main display (design 4.6). Starts again
    /// from nothing shown, so the guess made before the restore doesn't stand in for what
    /// was saved. A layout saved before each display had its own workspace keeps 1–9 on the
    /// main display, whatever display it named.
    mutating func restoreDisplays(_ snap: WMSnapshot) {
        for i in workspaces.indices { workspaces[i].lastShown = 0 }
        shown = [:]
        placeWorkspaces()
        for s in snap.workspaces where s.shown == true && hasWorkspace(s.number) {
            show(s.number, on: ws(s.number).display)
        }
        repairShown()
    }

    // MARK: - Rescue

    /// Frames that bring every window back on screen, for quit (including turning the WM
    /// off) and `teacup wm rescue` (4.9). Each window gets the frame it has on its own
    /// workspace (as if that were shown), moved and if need be shrunk into its screen's
    /// visible frame. Fullscreen windows are left alone, and so are minimised and hidden ones,
    /// unless they were parked when they went (another workspace's window whose app you hid):
    /// nothing else would bring those back on screen.
    public func rescueFrames() -> [WindowID: Rect] {
        var out: [WindowID: Rect] = [:]
        for w in workspaces {
            guard let s = screen(for: w.number) else { continue }
            for (id, r) in arrange(w.number) { out[id] = r.clamped(into: s.visibleFrame).rounded() }
            for id in w.away.map(\.id) {
                guard let m = windows[id], !m.isFullscreen, let r = m.reportedFrame,
                      Displays.isSliverEverywhere(r, in: screens, sliver: config.parkingSliver) else { continue }
                let back = m.isFloating ? m.floatFrame ?? r : r
                out[id] = back.clamped(into: s.visibleFrame).rounded()
            }
        }
        if let current = screen(for: currentWorkspace) {
            for id in sticky where !(windows[id]?.isUnplaced ?? true) {
                // Onto the display it's on.
                let f = floatFrame(id, on: current)
                let s = Displays.holder(of: f, in: screens) ?? current
                out[id] = f.clamped(into: s.visibleFrame).rounded()
            }
        }
        return out
    }

    // MARK: - Queries

    /// Whether the ID is a managed window or one of its tabs.
    public func knows(_ id: WindowID) -> Bool { owner(of: id) != nil }

    public func window(_ id: WindowID) -> WindowInfo? {
        guard let o = owner(of: id) else { return nil }
        return info(o, frame: targetFrame(of: o))
    }

    /// One window's description, with its target frame worked out by the caller.
    func info(_ o: WindowID, frame: Rect?) -> WindowInfo? {
        guard let w = windows[o] else { return nil }
        let loc = locate(o)
        var column: Int?, row: Int?
        if case .tiled(_, let c, let r)? = loc { (column, row) = (c, r) }
        let workspace: Int? = switch loc {
        case .tiled(let n, _, _)?, .floating(let n)?, .away(let n)?: n
        default: nil
        }
        return WindowInfo(id: o, pid: w.pid, bundleID: w.bundleID, title: w.title, workspace: workspace,
                          layout: w.isFloating ? .floating : .tiled, isSticky: w.isSticky,
                          isMinimised: w.isHidden, isFullscreen: w.isFullscreen,
                          isFocused: focusedWindow == o, column: column, row: row,
                          frame: frame, tabs: w.tabs)
    }

    /// Every managed window, by workspace, then column and row, then floating; sticky last.
    public func windowList() -> [WindowInfo] {
        var ids: [WindowID] = []
        for w in workspaces {
            ids += w.columns.flatMap(\.windows) + w.floating + w.away.map(\.id)
        }
        ids += sticky
        let targets = targetFrames
        return ids.compactMap { info($0, frame: targets[$0]) }
    }

    public func workspaceList() -> [WorkspaceInfo] {
        workspaces.map { w in
            WorkspaceInfo(number: w.number, screen: screen(for: w.number)?.id ?? 0, isVisible: isShown(w.number),
                          isCurrent: w.number == currentWorkspace,
                          isPrevious: w.number == previousWorkspace,
                          focusedWindow: focusedWindow(on: w.number),
                          columns: w.columns.map(\.windows), floating: w.floating, minimised: w.away.map(\.id),
                          windowCount: w.columns.reduce(0) { $0 + $1.windows.count } + w.floating.count + w.away.count)
        }
    }

    /// A column's width setting, for tests and `state --json`.
    public func columnWidth(workspace n: Int, column c: Int) -> SavedWidth? {
        guard hasWorkspace(n), ws(n).columns.indices.contains(c) else { return nil }
        return ws(n).columns[c].saved
    }

    /// The strip's scroll position on a workspace (points).
    public func viewOffset(workspace n: Int) -> Double {
        hasWorkspace(n) ? ws(n).viewOffset : 0
    }
}
