import Foundation
import TeaWMCore
import Testing

@Suite struct HoverFocusTests {
    /// Two halves, 2 focused.
    private func twoColumns(_ config: WMConfig = WMConfig()) -> Harness {
        var h = Harness(config)
        h.open(1)
        h.open(2)
        return h
    }

    @Test func hoverAsksForATickAndFocusesWhenItComes() {
        var h = twoColumns()
        let move = h.send(.pointerMoved(Point(x: 100, y: 500)))
        #expect(move.ticks == [h.time + 0.12])
        #expect(move.focused.isEmpty)
        #expect(h.focused == 2)
        let tick = h.send(.tick, after: 0.12)
        #expect(tick.focused == [1])
        #expect(tick.warps.isEmpty) // the pointer is already there
        #expect(h.focused == 1)
    }

    @Test func anEarlyTickDoesNothing() {
        var h = twoColumns()
        h.send(.pointerMoved(Point(x: 100, y: 500)))
        #expect(h.send(.tick, after: 0.05).focused.isEmpty)
        #expect(h.send(.tick, after: 0.07).focused == [1])
    }

    @Test func aLaterMoveOverTheSameWindowFocusesItToo() {
        var h = twoColumns()
        h.send(.pointerMoved(Point(x: 100, y: 500)))
        let again = h.send(.pointerMoved(Point(x: 120, y: 510)), after: 0.05)
        #expect(again.ticks.isEmpty) // still the same hover
        #expect(again.focused.isEmpty)
        #expect(h.send(.pointerMoved(Point(x: 130, y: 510)), after: 0.08).focused == [1])
    }

    @Test func movingToAnotherWindowRestartsTheDelay() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.cmd("focus left")
        h.cmd("focus left") // 1 and 2 visible, 1 focused
        h.send(.pointerMoved(Point(x: 900, y: 500)))
        h.send(.pointerMoved(Point(x: 100, y: 500)), after: 0.1) // back over the focused one
        #expect(h.send(.tick, after: 0.05).focused.isEmpty)
        #expect(h.focused == 1)
    }

    /// Hover focuses a partly visible column where it is; a click then scrolls it in.
    @Test func partlyVisibleColumnsFocusWithoutScrolling() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.cmd("focus left")
        h.cmd("cycle-width") // 3 hangs off the right at x = 1120
        #expect(h.wm.hitTest(Point(x: 1500, y: 500)) == PointerHit(window: 3, isFullyVisible: false, isFloating: false))
        #expect(h.send(.pointerMoved(Point(x: 1500, y: 500))).ticks.count == 1)
        let tick = h.send(.tick, after: 0.12)
        #expect(tick.focused == [3])
        #expect(tick.frames.isEmpty)
        #expect(tick.warps.isEmpty)
        // macOS confirming the focus, and more movement over it, leave the strip alone.
        #expect(h.send(.focusChanged(3), after: 0.05).frames.isEmpty)
        #expect(h.send(.pointerMoved(Point(x: 1400, y: 600)), after: 0.05).frames.isEmpty)
        #expect(h.send(.titleChanged(3, "new title"), after: 0.05).frames.isEmpty)
        #expect(h.frame(3) == col(1120, 840))
        // The click scrolls it into view.
        let click = h.send(.pointerClicked(Point(x: 1400, y: 600)), after: 0.5)
        #expect(click.frames[3] == col(840, 840))
        #expect(click.frames[2] == col(-280, 1120))
    }

    /// With padding, a column can be wholly on the display but partly outside the area. Hover
    /// focuses it without scrolling, and the next input scrolls it in: pointer moves too,
    /// which the idle shortcut must not skip.
    @Test func aColumnJustOutsideThePaddingScrollsOnTheNextMove() {
        var config = WMConfig()
        config.outerPadding = 20
        var h = Harness(config)
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.readBack(2, rect(840, 20, 830, 1010)) // 2 won't go narrower than 830
        #expect(h.frame(2) == rect(10, 20, 830, 1010))
        h.send(.pointerMoved(Point(x: 400, y: 500)))
        let tick = h.send(.tick, after: 0.12)
        #expect(tick.focused == [2])
        #expect(tick.frames.isEmpty)
        let move = h.send(.pointerMoved(Point(x: 410, y: 500)), after: 0.05)
        #expect(move.frames[2] == rect(20, 20, 830, 1010))
    }

    /// A command on the hover-focused column scrolls it into view as usual.
    @Test func aCommandAfterHoverScrolls() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.cmd("focus left")
        h.cmd("cycle-width")
        h.send(.pointerMoved(Point(x: 1500, y: 500)))
        h.send(.tick, after: 0.12)
        #expect(h.focused == 3)
        #expect(h.cmd("centre").frames[3] != nil)
    }

    @Test func sliversAreIgnored() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        // 1 is a sliver at the left edge.
        #expect(h.wm.hitTest(Point(x: 0, y: 500))?.isSliver == true)
        #expect(h.send(.pointerMoved(Point(x: 0, y: 500))).ticks.isEmpty)
        #expect(h.send(.tick, after: 1).focused.isEmpty)
        #expect(h.focused == 3)
    }

    @Test func movementFromAWarpIsIgnoredUntilThePointerLeavesIt() {
        var h = twoColumns()
        h.send(.pointerWarped(Point(x: 420, y: 525)))
        #expect(h.send(.pointerMoved(Point(x: 420, y: 525))).ticks.isEmpty)
        #expect(h.send(.pointerMoved(Point(x: 420.5, y: 525))).ticks.isEmpty)
        // A real move: hover works again.
        #expect(h.send(.pointerMoved(Point(x: 400, y: 525))).ticks.count == 1)
    }

    @Test func focusByOtherMeansCancelsAPendingHover() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.open(3)
        h.cmd("focus left")
        h.cmd("consume") // [1] [2 3], 2 focused
        h.send(.pointerMoved(Point(x: 100, y: 500)))
        h.send(.command(.focus(.down)), after: 0.05)
        #expect(h.send(.tick, after: 0.1).focused.isEmpty)
        #expect(h.focused == 3)
    }

    @Test func hoveringTheFocusedWindowOrNothingDoesNothing() {
        var h = twoColumns()
        #expect(h.send(.pointerMoved(Point(x: 1000, y: 500))).ticks.isEmpty)
        var empty = Harness()
        #expect(empty.send(.pointerMoved(Point(x: 1000, y: 500))).isEmpty)
    }

    @Test func hoverCanBeSwitchedOff() {
        var config = WMConfig()
        config.focusFollowsMouse = false
        var h = twoColumns(config)
        #expect(h.send(.pointerMoved(Point(x: 100, y: 500))).ticks.isEmpty)
        #expect(h.send(.tick, after: 1).focused.isEmpty)
    }

    @Test func floatingWindowsAreHitFirst() {
        var h = twoColumns()
        h.open(3, resizable: false, frame: rect(0, 0, 400, 300))
        #expect(h.wm.hitTest(Point(x: 800, y: 500)) == PointerHit(window: 3, isFullyVisible: true, isFloating: true))
        #expect(h.wm.hitTest(Point(x: 100, y: 100))?.window == 1)
        #expect(h.wm.hitTest(Point(x: 1600, y: 100))?.window == 2)
    }

    @Test func parkedWindowsAreNeverHit() {
        var h = twoColumns()
        h.cmd("workspace 2")
        #expect(h.wm.hitTest(Point(x: 1679.5, y: 1049.5)) == nil)
    }
}

@Suite struct SwapPointerTests {
    /// After a swap the pointer is over the neighbour; lazy mouse follows focus brings it back
    /// to the focused window, or the next nudge of the mouse would hover-focus the neighbour.
    @Test func swappingAwayFromThePointerWarpsIt() {
        var h = Harness()
        h.open(1)
        h.open(2) // [1][2], 2 focused on the right
        let e = h.cmd("swap left")
        #expect(h.columns() == [[2], [1]])
        #expect(h.focused == 2)
        #expect(e.warps.count == 1)
        #expect(e.warps.first?.0 == 2)
        #expect(e.warps.first?.1 == col(0, 840))
        #expect(e.warps.first?.3 == true) // only if the pointer is outside it
    }

    @Test func aSwapAtTheEdgeDoesNothing() {
        var h = Harness()
        h.open(1)
        h.open(2)
        #expect(h.cmd("swap right").warps.isEmpty)
    }
}

@Suite struct ClickTests {
    @Test func clickingAPartlyVisibleColumnFocusesItAndScrollsItIntoView() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.cmd("focus left")
        h.cmd("cycle-width") // 3 at x = 1120, partly visible
        let e = h.send(.pointerClicked(Point(x: 1500, y: 500)))
        #expect(h.focused == 3)
        #expect(e.frames[3] == col(840, 840))
        #expect(e.frames[2] == col(-280, 1120))
        // The click already focused the app, and the pointer is where you put it.
        #expect(e.focused.isEmpty)
        #expect(e.warps.isEmpty)
        // macOS then reports the focus change: nothing more to do.
        #expect(h.send(.focusChanged(3), after: 0.05).isEmpty)
    }

    @Test func clickingASliverFocusesIt() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.send(.pointerClicked(Point(x: 0, y: 500)))
        #expect(h.focused == 1)
        #expect(h.frame(1) == col(0, 840))
    }

    @Test func clickingTheDesktopDoesNothing() {
        var h = Harness()
        h.open(1, resizable: false, frame: rect(0, 0, 200, 200))
        #expect(h.send(.pointerClicked(Point(x: 10, y: 10))).isEmpty)
    }
}
