import Foundation
import TeaWMCore
import Testing

@Suite struct FullscreenPlaceholderTests {
    /// Three columns, view on 2 and 3, and 2 goes native fullscreen.
    private func setUp() -> Harness {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        return h
    }

    @Test func theColumnStaysAsAnEmptySlotAndTheWindowStaysFocused() {
        var h = setUp()
        let e = h.send(.fullscreenChanged(2, isFullscreen: true))
        #expect(e.setFrames.isEmpty) // nothing moves, and nothing is sent to the fullscreen window
        #expect(e.focused.isEmpty && e.warps.isEmpty)
        #expect(h.frame(2) == nil)
        #expect(h.frame(3) == col(840, 840))
        #expect(h.columns() == [[1], [2], [3]])
        #expect(h.focused == 2)
        #expect(h.info(2)?.isFullscreen == true)
    }

    @Test func focusingTheSlotBringsTheFullscreenWindowBack() {
        var h = setUp()
        h.send(.fullscreenChanged(2, isFullscreen: true))
        h.cmd("focus right")
        let e = h.cmd("focus left")
        #expect(e.raisedFullscreen == [2])
        #expect(e.warps.isEmpty)
        #expect(e.raised.isEmpty) // floating windows aren't raised over a fullscreen Space
    }

    @Test func switchingToItsWorkspaceBringsItBack() {
        var h = setUp()
        h.send(.fullscreenChanged(2, isFullscreen: true))
        let away = h.cmd("workspace 2")
        #expect(away.frames[2] == nil) // never parked
        #expect(away.frames[1] != nil && away.frames[3] != nil)
        #expect(h.cmd("workspace 1").raisedFullscreen == [2])
    }

    @Test func leavingFullscreenPutsItBackAtItsWidth() {
        var h = setUp()
        h.send(.fullscreenChanged(2, isFullscreen: true))
        #expect(h.readBack(2, laptop.frame).isEmpty) // screen-sized, ignored
        let e = h.send(.fullscreenChanged(2, isFullscreen: false))
        // macOS will have put it somewhere: its frame is sent again.
        #expect(e.frames == [2: col(0, 840)])
        #expect(h.width(1)?.spec == .fraction(0.5))
    }

    @Test func theIgnorePolicyTakesItOutOfTheStripInstead() {
        var config = WMConfig()
        config.rules = [WMRule(bundleID: "app.2", nativeFullscreen: .ignore)]
        var h = Harness(config)
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.send(.fullscreenChanged(2, isFullscreen: true))
        #expect(h.columns() == [[1], [3]])
        h.send(.fullscreenChanged(2, isFullscreen: false))
        #expect(h.columns() == [[1], [2], [3]])
    }

    /// With `ignore`, macOS has just slid to the window's own Space with it focused. The
    /// strip closes up behind it, but focusing, raising or warping anything would slide back.
    @Test func theIgnorePolicyLeavesMacOSFocusOnTheFullscreenWindow() {
        var config = WMConfig()
        config.rules = [WMRule(bundleID: "app.2", nativeFullscreen: .ignore)]
        var h = Harness(config)
        h.open(1)
        h.open(4, resizable: false) // a floating window that would otherwise be raised
        h.open(2)
        h.open(3)
        h.cmd("focus left")
        #expect(h.focused == 2)
        let e = h.send(.fullscreenChanged(2, isFullscreen: true))
        #expect(e.focused.isEmpty && e.warps.isEmpty && e.raised.isEmpty && !e.clearsFocus)
        #expect(!e.setFrames.isEmpty) // the strip closes up
        #expect(h.focused != 2)
        // Back from fullscreen: in its column again. Its focus is reported by the adapter.
        h.send(.fullscreenChanged(2, isFullscreen: false))
        #expect(h.columns() == [[1], [2], [3]])
    }

    @Test func theIgnorePolicyOnTheOnlyWindowDoesNotClearFocus() {
        var config = WMConfig()
        config.rules = [WMRule(bundleID: "app.1", nativeFullscreen: .ignore)]
        var h = Harness(config)
        h.open(1)
        let e = h.send(.fullscreenChanged(1, isFullscreen: true))
        #expect(e.visible.isEmpty)
        #expect(h.focused == nil)
    }

    /// At startup the sync's own focus goes ahead: the fullscreen window has none to keep.
    @Test func theIgnorePolicyFoundByTheStartupSyncKeepsTheStartupFocus() {
        var config = WMConfig()
        config.rules = [WMRule(bundleID: "app.2", nativeFullscreen: .ignore)]
        var h = Harness(config)
        let e = h.send(.syncWindows([facts(1), facts(2, fullscreen: true)], focused: 2))
        #expect(h.focused == 1)
        #expect(e.focused == [1])
        #expect(h.columns() == [[1]])
    }

    /// The menu's Fullscreen entry: you left the fullscreen Space some way teacup didn't see,
    /// so the window is still focused as far as the core knows. It must still be raised.
    @Test func focusWindowRaisesAFullscreenWindowThatIsAlreadyFocused() {
        var h = setUp()
        h.send(.fullscreenChanged(2, isFullscreen: true))
        #expect(h.focused == 2)
        #expect(h.cmd("focus-window 2").raisedFullscreen == [2])
    }

    @Test func aResyncFindingAFullscreenWindowLeavesFocusAlone() {
        var h = setUp()
        h.send(.syncWindows([facts(1), facts(2), facts(3)], focused: 3)) // the startup sync
        #expect(h.focused == 3)
        let all = [facts(1), facts(2, fullscreen: true), facts(3)]
        let e = h.send(.syncWindows(all, focused: 3)) // after wake
        #expect(h.info(2)?.isFullscreen == true)
        #expect(h.focused == 3)
        #expect(e.focused.isEmpty)
    }

    @Test func atStartupTheSavedFocusWinsOverAFullscreenWindow() {
        var before = Harness()
        before.open(1)
        before.open(2)
        before.cmd("focus left")
        var h = Harness(snapshot: before.wm.snapshot())
        let e = h.send(.syncWindows([facts(1), facts(2, fullscreen: true)], focused: 2))
        #expect(h.focused == 1)
        #expect(e.focused == [1])
        #expect(e.raisedFullscreen.isEmpty) // its Space isn't brought forward at startup
        #expect(h.info(2)?.isFullscreen == true)
    }

    @Test func aWindowAppearingFullscreenIsAPlaceholderStraightAway() {
        var h = Harness()
        h.open(1)
        h.send(.windowAppeared(facts(2, fullscreen: true)))
        #expect(h.columns() == [[1], [2]])
        #expect(h.frame(2) == nil)
        #expect(h.info(2)?.isFullscreen == true)
    }
}

@Suite struct MinimisedTests {
    @Test func aMinimisedWindowLeavesTheStripAndComesBackAtItsIndex() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.cmd("focus left")
        h.cmd("cycle-width") // 2 is ⅔, yours
        h.send(.windowMinimised(2))
        #expect(h.columns() == [[1], [3]])
        #expect(h.frame(2) == nil)
        #expect(h.info(2)?.isMinimised == true)
        #expect(h.wm.workspaceList()[0].minimised == [2])
        let e = h.send(.windowRestored(2))
        #expect(h.columns() == [[1], [2], [3]])
        #expect(h.width(1) == SavedWidth(.fraction(2.0 / 3), .user))
        #expect(e.frames[2] != nil)
    }

    @Test func minimisingTheFocusedWindowMovesFocusOnTheWorkspace() {
        var h = Harness()
        h.open(1)
        h.open(2)
        let e = h.send(.windowMinimised(2))
        #expect(h.focused == 1)
        #expect(e.focused == [1])
        #expect(e.frames[1] == col(0, 1680))
    }

    @Test func aWindowThatAppearsMinimisedWaitsOutsideTheStrip() {
        var h = Harness()
        h.open(1)
        h.send(.windowAppeared(facts(2, minimised: true)))
        #expect(h.columns() == [[1]])
        #expect(h.focused == 1)
        h.send(.windowRestored(2))
        #expect(h.columns() == [[1], [2]])
    }

    @Test func floatingAndStickyWindowsComeBackFloating() {
        var h = Harness()
        h.open(1)
        h.open(2, resizable: false)
        h.open(3, title: "Picture in Picture", frame: rect(1200, 700, 400, 225))
        h.send(.windowMinimised(2))
        h.send(.windowMinimised(3))
        #expect(h.frame(2) == nil && h.frame(3) == nil)
        h.send(.windowRestored(2))
        h.send(.windowRestored(3))
        #expect(h.floating() == [2])
        #expect(h.frame(3) == rect(1200, 700, 400, 225))
    }

    @Test func minimisedWindowsOnOtherWorkspacesComeBackParked() {
        var h = Harness()
        h.open(1)
        h.send(.windowMinimised(1))
        h.cmd("workspace 2")
        let e = h.send(.windowRestored(1))
        #expect(e.frames[1] == rect(1679, 1049, 1680, 1050))
        #expect(h.current == 2)
    }
}

@Suite struct TabTests {
    /// Finder (pid 7) with one tab group in a column next to another app.
    private func setUp() -> Harness {
        var h = Harness()
        h.open(1)
        h.open(10, pid: 7, bundle: "com.apple.finder")
        return h
    }

    @Test func switchingToAnUnknownTabWithTheSameFrameKeepsTheColumn() {
        var h = setUp()
        let e = h.send(.tabSwitched(facts(11, pid: 7, bundle: "com.apple.finder", frame: col(840, 840))))
        #expect(e.setFrames.isEmpty)
        #expect(h.columns() == [[1], [11]])
        #expect(h.info(11)?.tabs == [10])
        #expect(h.wm.knows(10))
        #expect(h.focused == 11)
        // Back to the first tab: already known.
        h.send(.tabSwitched(facts(10, pid: 7, bundle: "com.apple.finder", frame: col(840, 840))))
        #expect(h.columns() == [[1], [10]])
        #expect(h.info(10)?.tabs == [11])
    }

    @Test func theFrameReadBackCountsForMatching() {
        var h = setUp()
        h.readBack(10, rect(840, 0, 840, 1040)) // a little short
        h.send(.tabSwitched(facts(11, pid: 7, frame: rect(840, 0, 840, 1040))))
        #expect(h.columns() == [[1], [11]])
    }

    @Test func anUnmatchedTabSwitchIsANewWindow() {
        var h = setUp()
        h.send(.tabSwitched(facts(12, pid: 7, frame: rect(100, 100, 500, 500))))
        #expect(h.columns().count == 3)
        // Another app with the same frame is never a tab.
        h.send(.tabSwitched(facts(13, pid: 99, frame: h.frame(12)!)))
        #expect(h.columns().count == 4)
    }

    @Test func aDetachedTabBecomesItsOwnColumnNextToTheGroup() {
        var h = setUp()
        h.send(.tabSwitched(facts(11, pid: 7, frame: col(840, 840))))
        h.cmd("focus left")
        let e = h.send(.tabDetached(facts(10, pid: 7, bundle: "com.apple.finder")))
        #expect(h.columns() == [[1], [11], [10]])
        #expect(h.info(11)?.tabs == [])
        #expect(h.focused == 10)
        #expect(e.frames[10] != nil)
    }

    @Test func detachingTheSelectedTabLeavesAnotherInTheGroup() {
        var h = setUp()
        h.send(.tabSwitched(facts(11, pid: 7, frame: col(840, 840))))
        h.send(.tabDetached(facts(11, pid: 7)))
        #expect(h.columns() == [[1], [10], [11]])
        #expect(h.info(10)?.tabs == [])
    }

    @Test func closingTabsKeepsTheColumnUntilTheLastOne() {
        var h = setUp()
        h.send(.tabSwitched(facts(11, pid: 7, frame: col(840, 840))))
        h.send(.tabSwitched(facts(12, pid: 7, frame: col(840, 840))))
        #expect(h.info(12)?.tabs == [10, 11])
        #expect(h.close(10).visible.isEmpty) // a background tab
        let e = h.close(12) // the selected tab: another stands in, nothing moves
        #expect(e.setFrames.isEmpty)
        #expect(h.columns() == [[1], [11]])
        h.close(11)
        #expect(h.columns() == [[1]])
    }

    @Test func aFocusChangeToATabMakesItCurrent() {
        var h = setUp()
        h.send(.tabSwitched(facts(11, pid: 7, frame: col(840, 840))))
        h.cmd("focus left")
        h.send(.focusChanged(10), after: 5)
        #expect(h.columns() == [[1], [10]])
        #expect(h.focused == 10)
    }
}

@Suite struct FullscreenFloatingTests {
    @Test(arguments: [false, true]) func aFullscreenFloatingWindowIsLeftAlone(sticky: Bool) {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.open(3, resizable: false)
        if sticky { h.cmd("toggle-sticky") }
        #expect(h.focused == 3)
        let e = h.send(.fullscreenChanged(3, isFullscreen: true))
        #expect(e.frames[3] == nil)
        #expect(h.frame(3) == nil)
        h.cmd("focus left")
        let moved = h.cmd("cycle-width")
        #expect(moved.frames[3] == nil)
        #expect(!moved.raised.joined().contains(3))
        #expect(h.wm.rescueFrames()[3] == nil)
        // Back from fullscreen, it's sent to where it floats again.
        let back = h.send(.fullscreenChanged(3, isFullscreen: false))
        #expect(back.frames[3] == rect(440, 225, 800, 600))
    }
}

@Suite struct FullscreenIgnoreFocusTests {
    @Test func goingToAnIgnoredFullscreenWindowElsewhereLeavesMacOSFocusOnIt() {
        var config = WMConfig()
        config.rules = [WMRule(bundleID: "app.2", nativeFullscreen: .ignore)]
        var h = Harness(config)
        h.open(1)
        h.open(2)
        h.open(3, resizable: false)
        h.send(.focusChanged(2))
        h.send(.fullscreenChanged(2, isFullscreen: true))
        h.cmd("workspace 2")
        h.open(4)
        // ⌘-Tab back to the fullscreen window: its Space is in front already.
        let e = h.send(.focusChanged(2), after: 30)
        #expect(h.current == 1)
        #expect(e.focused.isEmpty && !e.clearsFocus && e.raised.isEmpty && e.warps.isEmpty)
    }
}

@Suite struct ComingBackTests {
    @Test func aStackRemembersItsRowWhenAWindowAboveCloses() {
        var h = Harness()
        for id: WindowID in 1 ... 4 { h.open(id) }
        h.cmd("focus left")
        h.cmd("focus left")
        h.cmd("focus left")
        h.cmd("consume")
        h.cmd("consume")
        #expect(h.columns() == [[1, 2, 3], [4]])
        h.cmd("focus down") // 2
        h.cmd("focus right") // 4
        h.close(1)
        h.cmd("focus left")
        #expect(h.focused == 2)
    }

    @Test func aMinimisedFullWidthWindowKeepsTheWidthFromBefore() throws {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("cycle-width")
        let width = h.width(1)
        #expect(width?.spec != .fraction(0.5))
        h.cmd("toggle-full-width")
        h.send(.windowMinimised(2))
        // Also through a restart while it's minimised.
        let saved = try JSONDecoder().decode(WMSnapshot.self, from: JSONEncoder().encode(h.wm.snapshot()))
        var r = Harness(snapshot: saved)
        r.send(.syncWindows([facts(1), facts(2, minimised: true)], focused: 1))
        for var x in [h, r] {
            x.send(.windowRestored(2))
            #expect(x.width(1)?.spec == .full)
            x.cmd("focus right")
            x.cmd("toggle-full-width")
            #expect(x.width(1) == width)
        }
    }
}
