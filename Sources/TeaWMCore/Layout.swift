import Foundation

// Turning the model into frames (design 3.1, 3.3), scrolling, and the hit test.
//
// Strip coordinates: column i starts at the sum of the widths and gaps before it, so the
// first column is at 0. A workspace's `viewOffset` is the strip position shown at the left
// edge of the usable area; screen x = area.minX + stripX - viewOffset.

extension WMCore {
    /// Where the strip lives: the visible frame minus the outer padding.
    func area(_ s: Screen) -> Rect { s.visibleFrame.insetBy(config.outerPadding) }

    /// A column's width in points. Fractions include a share of the gaps, so two ½ columns
    /// and the gap between them exactly fill the area (niri's formula).
    func width(of col: Column, on s: Screen) -> Double {
        let a = area(s).width, g = config.gaps
        let base: Double = switch col.width {
        case .fraction(let f): f * (a + g) - g
        case .full: a
        case .fill: s.frame.width
        }
        return max(base, col.forcedWidth ?? 0).rounded()
    }

    /// Each column's strip x and width.
    func stripLayout(_ n: Int, on s: Screen) -> [(x: Double, width: Double)] {
        var x = 0.0
        return ws(n).columns.map { col in
            let w = width(of: col, on: s)
            defer { x += w + config.gaps }
            return (x, w)
        }
    }

    /// The horizontal range a column must lie in to count as in view: the area, or for a
    /// fill-screen column the whole display.
    func viewBounds(_ col: Column, on s: Screen) -> (min: Double, max: Double) {
        col.width == .fill ? (s.frame.minX, s.frame.maxX) : (area(s).minX, area(s).maxX)
    }

    /// Frames for a workspace's windows as if it were shown, slivers included. Fullscreen and
    /// minimised windows have none.
    func arrange(_ n: Int) -> [WindowID: Rect] {
        guard let s = screen(for: n) else { return [:] }
        var out: [WindowID: Rect] = [:]
        let w = ws(n), a = area(s), g = config.gaps
        for (col, pos) in zip(w.columns, stripLayout(n, on: s)) {
            var x = columnScreenX(pos.x, workspace: n, screen: s, width: pos.width)
            let (top, height) = col.width == .fill ? (s.frame.minY, s.frame.height) : (a.minY, a.height)
            var park = false
            if screens.count > 1 {
                (x, park) = clearOfNeighbours(x, width: pos.width, top: top, height: height, on: s)
            }
            let rows = Double(col.windows.count)
            let h = (height - g * (rows - 1)) / rows
            for (r, id) in col.windows.enumerated() where !(windows[id]?.isFullscreen ?? true) {
                let rect = Rect(x: x, y: top + Double(r) * (h + g), width: pos.width, height: h).rounded()
                out[id] = park ? parked(rect, on: s) : rect
            }
        }
        for id in w.floating where !(windows[id]?.isUnplaced ?? true) {
            out[id] = floatFrame(id, on: s)
        }
        return out
    }

    /// A column's on-screen x, moved to a sliver at the display edge if less than the
    /// sliver would show (3.3): macOS pushes anything fully off-screen back to 40 pt.
    func columnScreenX(_ stripX: Double, workspace n: Int, screen s: Screen, width w: Double) -> Double {
        let x = area(s).minX + stripX - ws(n).viewOffset
        let visible = min(x + w, s.frame.maxX) - max(x, s.frame.minX)
        guard visible < config.parkingSliver else { return x }
        return x + w / 2 < s.frame.midX ? s.frame.minX - w + config.parkingSliver : s.frame.maxX - config.parkingSliver
    }

    /// With more than one display, a column must not show up on a neighbour (design 4.6).
    /// macOS draws a window only on the display holding most of it, so a partly visible
    /// column that is mostly over a neighbour would be drawn there, and a sliver's body would
    /// be too. Such a column goes to a sliver on an edge with no display beyond it, the side
    /// nearer its place first, or failing both, to a parking spot. Returns the x and whether
    /// to park it.
    func clearOfNeighbours(_ x: Double, width w: Double, top: Double, height: Double, on s: Screen) -> (Double, Bool) {
        let r = Rect(x: x, y: top, width: w, height: height)
        let mine = Displays.overlap(r, s.frame)
        let theirs = screens.filter { $0.id != s.id }.map { Displays.overlap(r, $0.frame) }.max() ?? 0
        if theirs == 0 || mine > theirs { return (x, false) }
        let left = s.frame.minX - w + config.parkingSliver, right = s.frame.maxX - config.parkingSliver
        let sides = x + w / 2 < s.frame.midX ? [left, right] : [right, left]
        for side in sides where Displays.isClear(Rect(x: side, y: top, width: w, height: height), of: s, in: screens) {
            return (side, false)
        }
        return (x, true)
    }

    func floatFrame(_ id: WindowID, on s: Screen) -> Rect {
        if let f = windows[id]?.floatFrame { return f }
        return centred(windows[id]?.naturalSize ?? Size(width: 800, height: 600), on: s)
    }

    /// New floating windows open centred (3.6), no larger than the visible frame.
    func centred(_ size: Size, on s: Screen) -> Rect {
        let v = s.visibleFrame
        let w = min(size.width, v.width), h = min(size.height, v.height)
        return Rect(x: v.midX - w / 2, y: v.midY - h / 2, width: w, height: h).rounded()
    }

    /// Where every window should be: each display's workspace laid out, every hidden
    /// workspace's windows parked at their own size, so switching back is a move and not a
    /// resize (3.3, spike 2): in the bottom-right corner with one display, and with more, off
    /// every display (`Displays.parkingSpot`). macOS pushes parked windows up by their
    /// title-bar height; that's fine, because frames are only re-sent when this target changes.
    public var targetFrames: [WindowID: Rect] {
        var out: [WindowID: Rect] = [:]
        for w in workspaces {
            let rects = arrange(w.number)
            if isShown(w.number) {
                out.merge(rects) { a, _ in a }
            } else if let s = screen(for: w.number) {
                for (id, r) in rects { out[id] = parked(r, on: s) }
            }
        }
        if let s = screen(for: currentWorkspace) {
            for id in sticky where !(windows[id]?.isUnplaced ?? true) {
                out[id] = floatFrame(id, on: s)
            }
        }
        return out
    }

    /// Where a window of a hidden workspace waits, at its own size: the bottom-right corner
    /// of its display, or with more than one display, a spot that shows on none of the others.
    func parked(_ r: Rect, on s: Screen) -> Rect {
        Displays.parkingSpot(r.size, home: s, screens: screens, sliver: config.parkingSliver)
    }

    /// One window's entry in `targetFrames`, laying out only its own workspace. For queries
    /// about a single window, which the adapter makes for every window an app reports.
    func targetFrame(of id: WindowID) -> Rect? {
        guard let w = windows[id] else { return nil }
        if w.isSticky {
            guard !w.isUnplaced, let s = screen(for: currentWorkspace) else { return nil }
            return floatFrame(id, on: s)
        }
        guard let n = workspaceOf(id), let r = arrange(n)[id] else { return nil }
        if isShown(n) { return r }
        return screen(for: n).map { parked(r, on: $0) }
    }

    /// The visible floating windows, bottom to top: other displays' first, then the current
    /// workspace's and the sticky ones, with the focused one last so raising them doesn't bury it.
    func raiseOrder() -> [WindowID] {
        let others = Set(shown.values).subtracting([currentWorkspace]).sorted().flatMap { ws($0).floating }
        var order = (others + ws(currentWorkspace).floating + sticky).filter { !(windows[$0]?.isUnplaced ?? true) }
        if let f = focusedWindow, let i = order.firstIndex(of: f) {
            order.remove(at: i)
            order.append(f)
        }
        return order
    }

    // MARK: - Scrolling

    /// Minimal scrolling (3.1): move the strip only as far as needed to show the column
    /// whole. A column wider than the view is aligned to its left edge.
    mutating func ensureVisible(workspace n: Int, column c: Int) {
        guard let s = screen(for: n), ws(n).columns.indices.contains(c) else { return }
        let pos = stripLayout(n, on: s)[c]
        let (lo, hi) = viewBounds(ws(n).columns[c], on: s)
        let x = area(s).minX + pos.x - ws(n).viewOffset
        var shift = 0.0
        if pos.width > hi - lo || x < lo {
            shift = x - lo
        } else if x + pos.width > hi {
            shift = x + pos.width - hi
        }
        if shift != 0 { withWorkspace(n) { $0.viewOffset += shift } }
    }

    /// `centre`: put the column's middle in the middle of the view.
    mutating func centre(workspace n: Int, column c: Int) {
        guard let s = screen(for: n), ws(n).columns.indices.contains(c) else { return }
        let pos = stripLayout(n, on: s)[c]
        let (lo, hi) = viewBounds(ws(n).columns[c], on: s)
        let x = area(s).minX + pos.x - ws(n).viewOffset
        withWorkspace(n) { $0.viewOffset += (x + pos.width / 2) - (lo + hi) / 2 }
    }

    /// After a column goes, don't leave empty space on the right that columns on the left
    /// could fill: pull the strip back as far as its right end allows.
    mutating func pullBack(workspace n: Int) {
        guard let s = screen(for: n) else { return }
        let end = stripLayout(n, on: s).last.map { $0.x + $0.width } ?? 0
        let limit = max(0, end - area(s).width)
        withWorkspace(n) { $0.viewOffset = min($0.viewOffset, limit) }
    }

    // MARK: - Hit test

    /// The window under `p` on the workspace shown on the display under it (the current one
    /// if `p` is on no display), floating windows first (they're on top, and any display's
    /// count, wherever they've been dragged). Parked windows are never hit: they belong to
    /// hidden workspaces.
    public func hitTest(_ p: Point) -> PointerHit? {
        let n = workspace(at: p) ?? currentWorkspace
        guard let s = screen(for: n) else { return nil }
        let rects = arrange(n)
        for id in raiseOrder().reversed() {
            let r: Rect? = if windows[id]?.isSticky == true {
                screen(for: currentWorkspace).map { floatFrame(id, on: $0) }
            } else if let m = workspaceOf(id), m != n {
                screen(for: m).map { floatFrame(id, on: $0) }
            } else {
                rects[id]
            }
            if let r, r.contains(p) { return PointerHit(window: id, isFullyVisible: true, isFloating: true) }
        }
        for col in ws(n).columns {
            for id in col.windows {
                guard let r = rects[id], r.contains(p) else { continue }
                let full = r.minX >= s.frame.minX - 0.5 && r.maxX <= s.frame.maxX + 0.5
                let visible = min(r.maxX, s.frame.maxX) - max(r.minX, s.frame.minX)
                return PointerHit(window: id, isFullyVisible: full, isSliver: visible <= config.parkingSliver + 0.5, isFloating: false)
            }
        }
        return nil
    }
}
