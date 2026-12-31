import Foundation

// Focus that teacup didn't start: external changes, hover and clicks (design 4.3).

extension WMCore {
    mutating func externalFocus(_ id: WindowID, lastInput: TimeInterval? = nil, time: TimeInterval) {
        // Unknown windows (unmanaged panels, a tab the adapter hasn't matched yet) are none of
        // our business.
        guard let o = owner(of: id) else {
            unknownFocus = FocusRequest(id: id, time: time)
            return
        }
        if o != id { rename(o, to: id) } // a background tab came forward
        // Our own focus request coming back, or nothing new.
        if focusedWindow == id { return }
        // An older request of ours arriving after a newer one (fast key repeat): stale.
        if focusRequests.dropLast().contains(where: { $0.id == id }), focusRequests.last?.id != id { return }

        guard let w = windows[id] else { return }
        let target = w.isSticky ? currentWorkspace : (workspaceOf(id) ?? currentWorkspace)

        // The close rule: just after a window closed (or was minimised) here, macOS activates
        // some other app, often one parked on another workspace. That's not you: stay, and put
        // focus back on this workspace. An app that takes a while to quit after closing its
        // window can make macOS do this later. If that left the workspace empty, nothing was
        // pressed or clicked since, and the window was already there, it still isn't you.
        if target != currentWorkspace, let lost = lastLossTime {
            let since = time - lost
            let quiet = lastInput.map { $0 < lost } ?? false
            if since <= config.closeActivationWindow
                || (quiet && since <= config.quitActivationWindow && focusedWindow == nil && !arrivedSinceLoss.contains(id))
            {
                step.refocus = true
                step.reason = .windowGone
                return
            }
        }

        if w.isHidden { restore(id) }
        if target != currentWorkspace { switchTo(target, reason: .external) }
        setFocus(id, reason: .external)
        // Still away: fullscreen with the `ignore` policy. macOS has its Space in front, and
        // focusing anything on its workspace would pull you back off it.
        if windows[id]?.isAway == true { step.keepMacOSFocus = true }
    }

    // MARK: - Focus follows mouse

    /// Hover focus (4.3) is a small state machine, so it stays deterministic without a clock:
    /// a move over an eligible window records it with the time and asks for a `tick` at
    /// `since + hoverDelay`; the tick (or a later move, if it comes late enough) focuses it,
    /// provided it's still the window under that point. Any focus change by other means
    /// cancels it.
    mutating func pointerMoved(_ p: Point, time: TimeInterval) {
        guard config.focusFollowsMouse else { return }
        // Movement teacup caused by warping. Compared by position, not time: the pointer
        // stays put after a warp until you move it, however long that takes.
        if let warp = warpPoint {
            if warp.distance(to: p) <= 1 {
                hover = nil
                return
            }
            warpPoint = nil
        }
        guard let hit = hitTest(p), !hit.isSliver, hit.window != focusedWindow else {
            hover = nil
            return
        }
        if hover?.window == hit.window {
            hover?.point = p
        } else {
            hover = Hover(window: hit.window, point: p, since: time)
            step.tick = time + config.hoverDelay
        }
        if let h = hover, time - h.since >= config.hoverDelay { hoverFocus() }
    }

    mutating func tick(_ time: TimeInterval) {
        guard let h = hover, time - h.since >= config.hoverDelay - 1e-6 else { return }
        hoverFocus()
    }

    private mutating func hoverFocus() {
        guard let h = hover else { return }
        hover = nil
        // The layout may have moved under a still pointer since: check again.
        guard let hit = hitTest(h.point), hit.window == h.window, !hit.isSliver else { return }
        // On another display, focus moves to that display's workspace.
        focusAnywhere(h.window, reason: .hover)
        // Partly visible columns too, without scrolling: that waits for a click (3.3).
        step.noScroll = true
        if !hit.isFullyVisible { hoverHeld = h.window }
    }

    /// A click focuses whatever is under it, partly visible or a sliver, and scrolls it into
    /// view (3.3). The app has already taken focus, so no focus effect is sent.
    mutating func pointerClicked(_ p: Point) {
        hover = nil
        warpPoint = nil
        guard let hit = hitTest(p) else { return }
        focusAnywhere(hit.window, reason: .click)
    }

    // MARK: - Screens

    /// Displays came, went or changed (design 4.5, 4.6). The workspace of a display that went
    /// moves to the main display, after 1–9 (or goes, if it had nothing in it); plugged back
    /// in, the display takes it back. The current workspace stays in front wherever it ends
    /// up. Every
    /// workspace whose display changed is re-fitted as on one monitor, and every frame is sent
    /// again.
    mutating func screensChanged(_ new: [Screen]) {
        guard !new.isEmpty else { return }
        let before = workspaceScreens()
        let oldScreens = screens
        // Floating windows can be on another display than their workspace's.
        let floatHomes = workspaces.flatMap { w in
            w.floating.map { id in (id, w.number, windows[id]?.floatFrame.flatMap { Displays.holder(of: $0, in: oldScreens) }) }
        }
        // Sticky windows are wherever they are, on whichever display: they move with it.
        let stickyHomes = sticky.map { id in
            (id, windows[id]?.floatFrame.flatMap { Displays.holder(of: $0, in: oldScreens) } ?? before[currentWorkspace])
        }
        screens = new
        placeWorkspaces()
        repairShown()
        pruneWorkspaces()
        // Only where the display really changed: a wake with the same display leaves a
        // centred strip or a window hanging off the edge alone.
        relocateMoved(before, oldScreens: oldScreens)
        // Those whose workspace's display didn't change, but the one they're on did or went.
        for (id, n, old) in floatHomes {
            guard let old, let home = screen(for: n), before[n]?.hasSameGeometry(as: home) == true else { continue }
            let s = screen(key: old.key) ?? home
            if !old.hasSameGeometry(as: s) { carryFloat(id, from: old, to: s, oldScreens: oldScreens) }
        }
        for (id, old) in stickyHomes {
            guard let old else { continue }
            let s = screen(key: old.key) ?? new[0]
            if !old.hasSameGeometry(as: s) { carryFloat(id, from: old, to: s, oldScreens: oldScreens) }
        }
        // macOS moves windows around on display changes: send everything again.
        sent = [:]
    }
}
