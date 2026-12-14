import Foundation

// Multiple displays (design 4.6): the geometry of an arrangement, where a hidden window can
// wait without showing up on a neighbouring display, and which workspace each display shows.

/// Pure geometry over an arrangement of displays.
public enum Displays {
    /// How far macOS may push a window parked at a bottom corner back up: by its title bar,
    /// 32–52 pt in spike 2, with room to spare. A corner is only used if the window, pushed up
    /// by this much, would still touch no other display.
    public static let parkingRise: Double = 100

    /// Left to right, then top to bottom: the order `next` and `prev` go through.
    public static func arranged(_ screens: [Screen]) -> [Screen] {
        screens.sorted { ($0.frame.minX, $0.frame.minY, $0.id) < ($1.frame.minX, $1.frame.minY, $1.id) }
    }

    /// The area two rectangles share; 0 if they only touch.
    public static func overlap(_ a: Rect, _ b: Rect) -> Double {
        let w = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let h = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        return w > 0 && h > 0 ? w * h : 0
    }

    /// The display holding most of `r`, which is where macOS shows a window with "Displays
    /// have separate Spaces" on: a window is drawn on one display only, and the part of it
    /// over another is cut off. Nil if `r` is on no display.
    public static func holder(of r: Rect, in screens: [Screen]) -> Screen? {
        var best: (Screen, Double)?
        for s in screens {
            let a = overlap(r, s.frame)
            if a > 0, a > (best?.1 ?? 0) { best = (s, a) }
        }
        return best?.0
    }

    /// Whether `r` touches no display but `home`.
    static func isClear(_ r: Rect, of home: Screen, in screens: [Screen]) -> Bool {
        !screens.contains { $0.id != home.id && overlap(r, $0.frame) > 0 }
    }

    /// Where a window of hidden workspace waits (design 4.6): off every display but for a
    /// `sliver` on one, so it never shows up on a neighbour.
    ///
    /// Tried in order on `home`, then on the main display, then on the others: the bottom-right
    /// corner, the bottom-left corner, then a sliver at the right and at the left edge. The
    /// first whose window touches no other display wins; a corner counts the window pushed up
    /// by `parkingRise` as well, since macOS moves it up by its title bar. With one display
    /// that's always the bottom-right corner, as before. If nothing is clear (a display
    /// hemmed in on every side by others), the bottom-right corner of `home`.
    public static func parkingSpot(_ size: Size, home: Screen, screens: [Screen], sliver: Double) -> Rect {
        let corner = Rect(x: home.frame.maxX - sliver, y: home.frame.maxY - sliver, width: size.width, height: size.height)
        guard screens.count > 1 else { return corner }
        let hosts = [home] + screens.filter { $0.id != home.id }
        for h in hosts {
            for spot in candidates(size, on: h, sliver: sliver) where isClear(spot.footprint, of: h, in: screens) {
                return spot.rect
            }
        }
        return corner
    }

    /// The four parking places on one display, with the area each could end up covering.
    static func candidates(_ size: Size, on h: Screen, sliver: Double) -> [(rect: Rect, footprint: Rect)] {
        let right = h.frame.maxX - sliver, left = h.frame.minX - size.width + sliver
        let bottom = h.frame.maxY - sliver, top = h.visibleFrame.minY
        func corner(_ x: Double) -> (Rect, Rect) {
            let r = Rect(x: x, y: bottom, width: size.width, height: size.height)
            return (r, Rect(x: x, y: bottom - parkingRise, width: size.width, height: size.height + parkingRise))
        }
        func side(_ x: Double) -> (Rect, Rect) {
            let r = Rect(x: x, y: top, width: size.width, height: size.height)
            return (r, r)
        }
        return [corner(right), corner(left), side(right), side(left)]
    }

    /// Whether `r` shows no more than a sliver on any display: a parking spot or an
    /// off-screen column, wherever it is.
    static func isSliverEverywhere(_ r: Rect, in screens: [Screen], sliver: Double) -> Bool {
        screens.allSatisfy { s in
            let w = min(r.maxX, s.frame.maxX) - max(r.minX, s.frame.minX)
            let h = min(r.maxY, s.frame.maxY) - max(r.minY, s.frame.minY)
            return w <= sliver + 1 || h <= 0
        }
    }

    /// Moves `r` from one display to another at the same relative place (its centre scaled
    /// with the visible frames), keeping its size. Clamping into the new display is left to
    /// the caller, as it is for a display that changed size.
    static func carry(_ r: Rect, from a: Screen, to b: Screen) -> Rect {
        if a.key == b.key {
            // The same display, moved in the arrangement (the main display changed, so the
            // origin did): it keeps its place on it.
            let dx = b.frame.minX - a.frame.minX, dy = b.frame.minY - a.frame.minY
            return Rect(x: r.x + dx, y: r.y + dy, width: r.width, height: r.height)
        }
        let va = a.visibleFrame, vb = b.visibleFrame
        guard va.width > 0, va.height > 0 else { return r }
        let cx = vb.minX + (r.midX - va.minX) * vb.width / va.width
        let cy = vb.minY + (r.midY - va.minY) * vb.height / va.height
        return Rect(x: cx - r.width / 2, y: cy - r.height / 2, width: r.width, height: r.height).rounded()
    }
}

/// The next or previous display, left to right (`focus-display`, `move-to-display`).
public enum DisplayStep: String, Codable, CaseIterable, Sendable {
    case next, prev
}

// MARK: - Which workspace each display shows

extension WMCore {
    /// The display a workspace is on: shown there, or hidden and parked there.
    func screen(for n: Int) -> Screen? {
        let key = ws(n).display
        return screens.first { $0.key == key } ?? screens.first
    }

    func screen(key: String) -> Screen? { screens.first { $0.key == key } }

    /// Whether workspace `n` is on a display now. Exactly one is per display.
    func isShown(_ n: Int) -> Bool { shown[ws(n).display] == n }

    /// The workspace shown on the display under `p`, if `p` is on one.
    func workspace(at p: Point) -> Int? {
        guard let s = screens.first(where: { $0.frame.contains(p) }) else { return nil }
        return shown[s.key]
    }

    /// The workspace shown on the display holding most of `r`.
    func workspace(holding r: Rect) -> Int? {
        Displays.holder(of: r, in: screens).flatMap { shown[$0.key] }
    }

    /// The display a pinned workspace lives on, if the pin names one that's connected.
    func pinnedDisplay(_ n: Int) -> Screen? {
        config.pins[n].flatMap { $0.resolve(in: screens) }
    }

    /// The display after (or before) the focused one, left to right, wrapping. Nil with one.
    func display(_ step: DisplayStep) -> Screen? {
        let order = Displays.arranged(screens)
        guard order.count > 1, let here = screen(for: currentWorkspace),
              let i = order.firstIndex(where: { $0.key == here.key }) else { return nil }
        let j = (i + (step == .next ? 1 : order.count - 1)) % order.count
        return order[j]
    }

    /// Every workspace's display, to tell afterwards which moved (`relocateMoved`).
    func workspaceScreens() -> [Screen?] {
        (1 ... Self.workspaceCount).map { screen(for: $0) }
    }

    /// Shows `n` on the display `key`, in place of what it showed. Only records it: whoever
    /// moves a workspace calls `relocateMoved` afterwards.
    mutating func show(_ n: Int, on key: String) {
        workspaces[n - 1].display = key
        for (k, m) in shown where m == n && k != key { shown[k] = nil }
        showCount += 1
        workspaces[n - 1].lastShown = showCount
        shown[key] = n
    }

    /// Puts every workspace on a connected display: back to the one it was unplugged from,
    /// onto its pin, or, if its own display has gone, onto the main display, remembering which
    /// it was so plugging it back in returns it (design 4.6). Only records it.
    mutating func placeWorkspaces() {
        guard let main = screens.first else { return }
        let present = Set(screens.map(\.key))
        for i in workspaces.indices {
            if let r = workspaces[i].returnTo, present.contains(r) {
                workspaces[i].display = r
                workspaces[i].returnTo = nil
                // What the display showed when it left, it shows again.
                if workspaces[i].returnShown {
                    showCount += 1
                    workspaces[i].lastShown = showCount
                }
                workspaces[i].returnShown = false
            }
            if let pin = pinnedDisplay(i + 1) {
                workspaces[i].display = pin.key
            } else if !present.contains(workspaces[i].display) {
                // A workspace that has moved on before keeps the display it first came from.
                if workspaces[i].returnTo == nil, !workspaces[i].display.isEmpty {
                    workspaces[i].returnTo = workspaces[i].display
                    workspaces[i].returnShown = shown[workspaces[i].display] == i + 1
                }
                workspaces[i].display = main.key
            }
        }
    }

    /// Makes every connected display show one workspace that's on it, the current workspace
    /// among them. Only records it.
    mutating func repairShown() {
        let present = Set(screens.map(\.key))
        shown = shown.filter { present.contains($0.key) && ws($0.value).display == $0.key }
        guard !screens.isEmpty else { return }
        // Where you were working stays in front, on whichever display it's on now.
        if !isShown(currentWorkspace) { show(currentWorkspace, on: ws(currentWorkspace).display) }
        for s in screens where shown[s.key] == nil {
            if let n = chooseShown(for: s.key) { show(n, on: s.key) }
        }
    }

    /// What a display with nothing to show shows: the workspace on it shown most recently
    /// (the lowest-numbered at first), else the lowest-numbered unused one (no windows, not
    /// even minimised) not pinned to another display, so a monitor plugged in doesn't take
    /// windows away from where they are, else any not shown and not pinned elsewhere, else any
    /// not shown. Nil only with more displays than workspaces.
    func chooseShown(for key: String) -> Int? {
        let taken = Set(shown.values)
        let here = workspaces.filter { $0.display == key && !taken.contains($0.number) }
        if let best = here.max(by: { ($0.lastShown, -$0.number) < ($1.lastShown, -$1.number) }) {
            return best.number
        }
        let free = (1 ... Self.workspaceCount).filter { !taken.contains($0) }
        let unpinned = free.filter { pinnedDisplay($0) == nil }
        return unpinned.first { ws($0).isEmpty && ws($0).away.isEmpty } ?? unpinned.first ?? free.first
    }

    /// After workspaces changed display (or a display changed size), the same as for a
    /// display change on one monitor: each moved workspace's view is scaled to the new width
    /// so the same columns stay in view, then pulled back, and its floating windows are
    /// carried along and brought inside the visible frame.
    /// - Parameter oldScreens: the displays before, to tell which one a floating window was on.
    mutating func relocateMoved(_ before: [Screen?], oldScreens: [Screen]) {
        for n in 1 ... Self.workspaceCount {
            guard let s = screen(for: n), let old = before[n - 1], !old.hasSameGeometry(as: s) else { continue }
            // Columns are fractions of the area (plus their share of the gaps), so scaling the
            // view by the same factor keeps the same columns in view. Then don't leave empty
            // space on the right, as after a close.
            let was = area(old).width + config.gaps
            if was > 0 {
                let factor = (area(s).width + config.gaps) / was
                withWorkspace(n) { $0.viewOffset = ($0.viewOffset * factor).rounded() }
            }
            pullBack(workspace: n)
            // Floating windows go with it, then come inside the visible frame if they're not.
            for id in ws(n).floating { carryFloat(id, from: old, to: s, oldScreens: oldScreens) }
            // So do minimised ones, to come back on the right display; only for another
            // display, as one display changing size never touched them.
            if old.key != s.key {
                for a in ws(n).away where a.wasFloating { carryFloat(a.id, from: old, to: s, oldScreens: oldScreens) }
            }
        }
    }

    /// Takes a floating window from the display it was on (or `fallback`) to `s`, and brings
    /// it inside the visible frame if it isn't.
    mutating func carryFloat(_ id: WindowID, from fallback: Screen, to s: Screen, oldScreens: [Screen]) {
        guard var f = windows[id]?.floatFrame else { return }
        let from = Displays.holder(of: f, in: oldScreens) ?? fallback
        if !from.hasSameGeometry(as: s) { f = Displays.carry(f, from: from, to: s) }
        if !s.visibleFrame.contains(f) { f = f.clamped(into: s.visibleFrame).rounded() }
        windows[id]?.floatFrame = f
    }

    /// Switches focus to `id` wherever it is: on another display's workspace, focus moves to
    /// that display (hover, clicks, a window going fullscreen there).
    mutating func focusAnywhere(_ id: WindowID, reason: FocusReason) {
        if let n = workspaceOf(id), n != currentWorkspace, isShown(n) { switchTo(n, reason: reason) }
        setFocus(id, reason: reason)
    }

    // MARK: - Display commands

    /// `focus-display next|prev`: the workspace shown there becomes current.
    mutating func focusDisplay(_ step: DisplayStep) {
        guard let d = display(step), let n = shown[d.key] else { return }
        switchTo(n, reason: .command)
    }

    /// `move-to-display next|prev`: the focused window goes to the workspace shown there.
    mutating func moveToDisplay(_ step: DisplayStep) {
        guard let d = display(step), let n = shown[d.key] else { return }
        moveFocused(to: n)
    }

    /// `move-workspace-to-display next|prev`: the current workspace goes to that display, and
    /// you with it. The display it left shows what it showed before. A pinned workspace stays.
    mutating func moveWorkspaceToDisplay(_ step: DisplayStep) {
        let n = currentWorkspace
        guard pinnedDisplay(n) == nil, let d = display(step) else { return }
        let before = workspaceScreens()
        let from = ws(n).display
        // Put here on purpose: plugging its old display back in no longer takes it there.
        workspaces[n - 1].returnTo = nil
        workspaces[n - 1].returnShown = false
        show(n, on: d.key)
        if shown[from] == nil, let m = chooseShown(for: from) { show(m, on: from) }
        relocateMoved(before, oldScreens: screens)
    }

    // MARK: - Queries

    /// Every display, left to right, for `tw wm displays` and `status`.
    public func displayList() -> [DisplayInfo] {
        let main = screens.first?.key
        let focused = screen(for: currentWorkspace)?.key
        return Displays.arranged(screens).map { s in
            DisplayInfo(id: s.id, uuid: s.uuid, name: s.name, isMain: s.key == main, isBuiltIn: s.isBuiltIn,
                        isFocused: s.key == focused, frame: s.frame, visibleFrame: s.visibleFrame,
                        workspace: shown[s.key],
                        workspaces: workspaces.filter { $0.display == s.key }.map(\.number),
                        pinned: config.pins.keys.sorted().filter { pinnedDisplay($0)?.key == s.key })
        }
    }
}
