import Foundation
import TeaWMCore
import Testing

@Suite struct FocusAndSwapTests {
    @Test func focusMovesBetweenColumnsWithoutWrapping() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.cmd("focus left")
        #expect(h.focused == 2)
        h.cmd("focus left")
        #expect(h.focused == 1)
        #expect(h.cmd("focus left").visible.isEmpty)
        h.cmd("focus right")
        h.cmd("focus right")
        #expect(h.focused == 3)
        #expect(h.cmd("focus right").visible.isEmpty)
    }

    @Test func upAndDownMoveWithinAStackAndColumnsRememberTheirRow() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.open(3)
        h.cmd("focus left")
        h.cmd("consume") // [1] [2 3]
        #expect(h.columns() == [[1], [2, 3]])
        h.cmd("focus down")
        #expect(h.focused == 3)
        #expect(h.cmd("focus down").visible.isEmpty)
        h.cmd("focus left")
        h.cmd("focus right")
        #expect(h.focused == 3) // back to the row it was on
        h.cmd("focus up")
        #expect(h.focused == 2)
    }

    @Test func swapMovesTheColumnOrTheWindowInItsColumn() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.cmd("swap left")
        #expect(h.columns() == [[1], [3], [2]])
        #expect(h.focused == 3)
        h.cmd("swap left")
        #expect(h.columns() == [[3], [1], [2]])
        #expect(h.frame(3) == col(0, 840)) // scrolled to keep it in view
        #expect(h.cmd("swap left").visible.isEmpty)
        h.cmd("focus right")
        h.cmd("consume") // [3] [1 2]
        h.cmd("swap down")
        #expect(h.columns() == [[3], [2, 1]])
        #expect(h.focused == 1)
        #expect(h.frame(1)?.minY == 525)
    }

    @Test func consumeAndExpelStackAndUnstack() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.cmd("focus left")
        h.cmd("focus left")
        h.cmd("consume")
        #expect(h.columns() == [[1, 2], [3]])
        #expect(h.focused == 1)
        h.cmd("consume")
        // One column left: the hybrid rule makes it full width.
        #expect(h.columns() == [[1, 2, 3]])
        #expect(h.width(0)?.spec == .full)
        #expect(h.frame(3) == rect(0, 700, 1680, 350))
        #expect(h.cmd("consume").visible.isEmpty)
        h.cmd("focus down")
        h.cmd("expel")
        #expect(h.columns() == [[1, 3], [2]])
        #expect(h.focused == 2)
        #expect(h.width(0)?.spec == .fraction(0.5))
        h.cmd("focus left")
        h.cmd("focus down")
        h.cmd("expel")
        h.cmd("focus left")
        #expect(h.cmd("expel").visible.isEmpty) // alone in its column
    }

    @Test func focusWindowSwitchesWorkspaceAndScrolls() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.cmd("workspace 2")
        let e = h.cmd("focus-window 1")
        #expect(h.current == 1)
        #expect(h.focused == 1)
        #expect(e.frames[1] == col(0, 840))
        #expect(e.focused == [1])
        #expect(h.cmd("focus-window 999").visible.isEmpty)
    }
}

@Suite struct FocusAfterCloseTests {
    @Test func focusGoesToThePreviouslyFocusedWindow() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.cmd("focus-window 1")
        h.cmd("focus-window 3")
        let e = h.close(3)
        #expect(h.focused == 1)
        #expect(e.focused == [1])
        #expect(e.warps.map(\.2) == [.windowGone])
    }

    @Test func withoutHistoryItFallsBackLeftThenRight() throws {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        // Restore a layout where only 2 was ever focused.
        var snap = h.wm.snapshot()
        snap.workspaces[0].focusHistory = [WindowKey(id: 2, pid: 20)]
        var r = Harness(snapshot: snap)
        r.send(.syncWindows((1 ... 3).map { facts($0) }, focused: nil))
        #expect(r.focused == 2)
        r.close(2)
        #expect(r.focused == 1) // left

        var snap2 = h.wm.snapshot()
        snap2.workspaces[0].focusHistory = [WindowKey(id: 1, pid: 10)]
        var s = Harness(snapshot: snap2)
        s.send(.syncWindows((1 ... 3).map { facts($0) }, focused: nil))
        s.close(1)
        #expect(s.focused == 2) // nothing on the left: right
    }

    @Test func closingTheLastWindowLeavesNothingFocusedAndStays() {
        var h = Harness()
        h.open(1)
        h.cmd("workspace 2")
        h.open(2)
        let e = h.close(2)
        #expect(e.clearsFocus)
        #expect(h.focused == nil)
        #expect(h.current == 2)
    }

    @Test func closingAnUnfocusedWindowKeepsFocus() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        let e = h.close(1)
        #expect(h.focused == 3)
        #expect(e.focused.isEmpty)
    }

    @Test func closingAWindowOnAnotherWorkspaceRepairsThatWorkspacesFocus() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("workspace 2")
        h.close(2)
        #expect(h.cmd("workspace 1").focused == [1])
    }
}

@Suite struct ExternalFocusTests {
    @Test func externalFocusSwitchesWorkspaceAndScrolls() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.cmd("workspace 2")
        h.open(4)
        let e = h.send(.focusChanged(1))
        #expect(h.current == 1)
        #expect(h.focused == 1)
        #expect(e.frames[1] == col(0, 840))
        // The window already has focus: no focus effect, but the pointer follows.
        #expect(e.focused.isEmpty)
        #expect(e.warps.map(\.0) == [1])
    }

    @Test func ourOwnFocusComingBackDoesNothing() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("focus left")
        #expect(h.send(.focusChanged(1), after: 0.05).isEmpty)
    }

    @Test func aStaleEchoOfAnOlderRequestIsIgnored() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.send(.command(.focus(.left)), after: 0.1) // asks for 2
        h.send(.command(.focus(.left)), after: 0.1) // asks for 1
        // macOS reports 2 after we already moved on.
        #expect(h.send(.focusChanged(2), after: 0.05).isEmpty)
        #expect(h.focused == 1)
        // Much later, focusing 2 is you.
        h.send(.focusChanged(2), after: 5)
        #expect(h.focused == 2)
    }

    @Test func unknownWindowsAreIgnored() {
        var h = Harness()
        h.open(1)
        #expect(h.send(.focusChanged(42)).isEmpty)
    }

    @Test func focusingAStickyWindowDoesNotSwitch() {
        var h = Harness()
        h.open(1, title: "Picture in Picture")
        h.cmd("workspace 3")
        h.open(2)
        h.send(.focusChanged(1))
        #expect(h.current == 3)
        #expect(h.focused == 1)
    }

    @Test func focusingAMinimisedWindowRestoresIt() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.send(.windowMinimised(2))
        h.send(.focusChanged(2))
        #expect(h.columns() == [[1], [2]])
        #expect(h.focused == 2)
    }
}

@Suite struct CloseRuleTests {
    /// Workspace 1 holds 1 and 2; workspace 2 holds 3 and 4, where you are.
    private func setUp() -> Harness {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("workspace 2")
        h.open(3)
        h.open(4)
        return h
    }

    @Test func macOSActivatingAnotherWorkspacesAppAfterACloseIsUndone() {
        var h = setUp()
        h.close(4)
        let e = h.send(.focusChanged(1), after: 0.1)
        #expect(h.current == 2)
        #expect(h.focused == 3)
        #expect(e.focused == [3]) // put focus back here
    }

    @Test func itAlsoAppliesAfterMinimising() {
        var h = setUp()
        h.send(.windowMinimised(4))
        h.send(.focusChanged(1), after: 0.2)
        #expect(h.current == 2)
    }

    @Test func closingTheLastWindowThenAnActivationClearsFocusAgain() {
        var h = Harness()
        h.open(1)
        h.cmd("workspace 2")
        h.open(2)
        h.close(2)
        let e = h.send(.focusChanged(1), after: 0.1)
        #expect(h.current == 2)
        #expect(e.clearsFocus)
    }

    @Test func afterTheWindowItIsYou() {
        var h = setUp()
        h.close(4)
        h.send(.focusChanged(1), after: 0.5)
        #expect(h.current == 1)
    }

    /// Workspace 1 holds 1 and 2; you're on 2, whose only window is 3.
    private func lastWindow(_ config: WMConfig = WMConfig()) -> Harness {
        var h = Harness(config)
        h.open(1)
        h.open(2)
        h.cmd("workspace 2")
        h.open(3)
        return h
    }

    /// ⌘Q on an app that exits a while after closing its last window here: macOS's activation
    /// comes later than the close rule's 0.3 s, but nothing was pressed or clicked since.
    @Test func aLateActivationWithNoInputAfterTheLastWindowClosedIsStillMacOS() {
        var h = lastWindow()
        h.close(3)
        let closed = h.time
        let e = h.send(.focusChanged(1, lastInput: closed - 0.4), after: 1)
        #expect(h.current == 2)
        #expect(e.clearsFocus)
    }

    /// ⌘-Tab or a Dock click after the close is you.
    @Test func aKeyPressOrClickSinceTheCloseIsYou() {
        var h = lastWindow()
        h.close(3)
        let closed = h.time
        h.send(.focusChanged(1, lastInput: closed + 0.5), after: 1)
        #expect(h.current == 1)
    }

    /// With a window left here, focus went to it, and a later activation is followed.
    @Test func theLongerRuleNeedsTheWorkspaceEmpty() {
        var h = setUp()
        h.close(4)
        let closed = h.time
        h.send(.focusChanged(1, lastInput: closed - 0.4), after: 1)
        #expect(h.current == 1)
    }

    @Test func afterTheQuitWindowItIsYouAnyway() {
        var h = lastWindow()
        h.close(3)
        let closed = h.time
        h.send(.focusChanged(1, lastInput: closed - 0.4), after: 1.6)
        #expect(h.current == 1)
    }

    /// An app opening a window elsewhere and focusing it isn't a quitting app's doing.
    @Test func aWindowThatAppearedSinceTheCloseIsFollowed() {
        var config = WMConfig()
        config.rules = [WMRule(bundleID: "app.5", workspace: 1)]
        var h = lastWindow(config)
        h.close(3)
        let closed = h.time
        h.open(5) // homed to 1
        h.send(.focusChanged(5, lastInput: closed - 0.4), after: 0.5)
        #expect(h.current == 1)
        #expect(h.focused == 5)
    }

    @Test func aZeroQuitWindowTurnsTheLongerRuleOff() {
        var config = WMConfig()
        config.quitActivationWindow = 0
        var h = lastWindow(config)
        h.close(3)
        let closed = h.time
        h.send(.focusChanged(1, lastInput: closed - 0.4), after: 1)
        #expect(h.current == 1)
    }

    @Test func focusOnTheSameWorkspaceIsAccepted() {
        var h = setUp()
        h.open(5)
        h.close(5)
        h.send(.focusChanged(3), after: 0.1)
        #expect(h.focused == 3)
        #expect(h.current == 2)
    }

    @Test func aCloseOnAHiddenWorkspaceDoesNotArmIt() {
        var h = setUp()
        h.close(2) // parked on workspace 1
        h.send(.focusChanged(1), after: 0.1)
        #expect(h.current == 1)
    }
}

@Suite struct MouseFollowsFocusTests {
    @Test func keyboardFocusWarpsLazilyByDefault() {
        var h = Harness()
        h.open(1)
        h.open(2)
        let e = h.cmd("focus left")
        #expect(e.warps.count == 1)
        let (id, frame, reason, lazy) = e.warps[0]
        #expect(id == 1 && frame == col(0, 840) && reason == .command && lazy)
        // The warp comes after the focus.
        let f = e.firstIndex { if case .focus = $0 { true } else { false } }!
        let w = e.firstIndex { if case .warpPointer = $0 { true } else { false } }!
        #expect(f < w)
    }

    @Test func alwaysAndOffAreHonoured() {
        var config = WMConfig()
        config.mouseFollowsFocus = .always
        var h = Harness(config)
        h.open(1)
        h.open(2)
        #expect(h.cmd("focus left").warps.first?.3 == false)
        config.mouseFollowsFocus = .off
        h.send(.configChanged(config))
        #expect(h.cmd("focus right").warps.isEmpty)
    }

    @Test func newWindowsAndWorkspaceSwitchesWarpToo() {
        var h = Harness()
        #expect(h.open(1).warps.map(\.2) == [.newWindow])
        h.cmd("workspace 2")
        #expect(h.cmd("workspace 1").warps.map(\.0) == [1])
    }
}
