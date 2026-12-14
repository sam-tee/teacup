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
        setFocus(h.window, reason: .hover)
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
        setFocus(hit.window, reason: .click)
    }

    // MARK: - Screens

    mutating func screensChanged(_ new: [Screen]) {
        guard !new.isEmpty else { return }
        let before = workspaces.map { screen(for: $0.number) }
        screens = new
        let ids = Set(new.map(\.id))
        for i in workspaces.indices where !ids.contains(workspaces[i].screen) {
            workspaces[i].screen = new[0].id
        }
        // Only where the display really changed: a wake with the same display leaves a
        // centred strip or a window hanging off the edge alone.
        for n in 1 ... Self.workspaceCount {
            guard let s = screen(for: n), let old = before[n - 1], old != s else { continue }
            // Columns are fractions of the area (plus their share of the gaps), so scaling the
            // view by the same factor keeps the same columns in view. Then don't leave empty
            // space on the right, as after a close.
            let was = area(old).width + config.gaps
            if was > 0 {
                let factor = (area(s).width + config.gaps) / was
                withWorkspace(n) { $0.viewOffset = ($0.viewOffset * factor).rounded() }
            }
            pullBack(workspace: n)
            // Floating windows that would now be off the visible frame come back inside it.
            for id in ws(n).floating { clampFloatFrame(id, into: s) }
            if n == currentWorkspace {
                for id in sticky { clampFloatFrame(id, into: s) }
            }
        }
        // macOS moves windows around on display changes: send everything again.
        sent = [:]
    }

    private mutating func clampFloatFrame(_ id: WindowID, into s: Screen) {
        guard let f = windows[id]?.floatFrame, !s.visibleFrame.contains(f) else { return }
        windows[id]?.floatFrame = f.clamped(into: s.visibleFrame).rounded()
    }
}
