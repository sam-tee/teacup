import Foundation
import TeaWMCore
import Testing

@Suite struct WorkspaceTests {
    @Test func switchingRestoresEachWorkspacesLastFocusedWindow() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("focus left")
        h.cmd("workspace 2")
        h.open(3)
        h.open(4)
        let e = h.cmd("workspace 1")
        #expect(e.focused == [1])
        #expect(h.focused == 1)
        #expect(h.cmd("workspace 2").focused == [4])
    }

    @Test func switchingToAnEmptyWorkspaceFocusesNothing() {
        var h = Harness()
        h.open(1)
        let e = h.cmd("workspace 5")
        #expect(e.clearsFocus)
        #expect(e.focused.isEmpty)
        #expect(h.focused == nil)
        #expect(h.current == 5)
        #expect(h.cmd("workspace 5").visible.isEmpty) // already there
    }

    @Test func movingAWindowTakesYouWithItByDefault() {
        var h = Harness()
        h.open(1)
        h.open(2)
        let e = h.cmd("move-to-workspace 3")
        #expect(h.current == 3)
        #expect(h.focused == 2)
        #expect(h.columns(3) == [[2]])
        #expect(h.columns(1) == [[1]])
        // It's alone there now, so full width; 1 is alone too, and parked.
        #expect(e.frames[2] == col(0, 1680))
        #expect(e.frames[1] == rect(1679, 1049, 1680, 1050))
        #expect(e.focused == [2])
    }

    @Test func movingWithoutFollowingKeepsYouAndRefocuses() {
        var config = WMConfig()
        config.followMovedWindow = false
        var h = Harness(config)
        h.open(1)
        h.open(2)
        let e = h.cmd("move-to-workspace 3")
        #expect(h.current == 1)
        #expect(h.focused == 1)
        #expect(e.focused == [1])
        // Switching there later finds it focused.
        #expect(h.cmd("workspace 3").focused == [2])
    }

    @Test func aMovedLoneWindowKeepsItsOwnWidth() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("cycle-width") // ⅔, yours
        h.cmd("workspace 4")
        h.open(3)
        h.cmd("workspace 1")
        h.cmd("move-to-workspace 4")
        #expect(h.columns() == [[3], [2]])
        #expect(h.width(1) == SavedWidth(.fraction(2.0 / 3), .user))
    }

    @Test func movingToTheCurrentWorkspaceDoesNothing() {
        var h = Harness()
        h.open(1)
        #expect(h.cmd("move-to-workspace 1").visible.isEmpty)
    }

    @Test func previousWorkspaceJumpsBack() {
        var h = Harness()
        h.open(1)
        h.cmd("workspace 4")
        h.cmd("workspace 7")
        h.cmd("workspace-previous")
        #expect(h.current == 4)
        h.cmd("workspace-previous")
        #expect(h.current == 7)
    }

    @Test func nextAndPreviousSkipEmptyWorkspacesAndStopAtTheEnds() {
        var h = Harness()
        h.open(1)
        h.cmd("workspace 3")
        h.open(2)
        h.cmd("workspace 6")
        h.open(3)
        h.cmd("workspace 1")
        h.cmd("workspace-next")
        #expect(h.current == 3)
        h.cmd("workspace-next")
        #expect(h.current == 6)
        #expect(h.cmd("workspace-next").visible.isEmpty) // nothing beyond 6: stay
        #expect(h.current == 6)
        h.cmd("workspace-prev")
        h.cmd("workspace-prev")
        #expect(h.current == 1)
        h.cmd("workspace-prev")
        #expect(h.current == 1)
    }

    @Test func nextAndPreviousCanWrapAndVisitEmptyWorkspaces() {
        var config = WMConfig()
        config.wrap = true
        var h = Harness(config)
        h.open(1)
        h.cmd("workspace 6")
        h.open(2)
        h.cmd("workspace-next")
        #expect(h.current == 1) // wrapped past 9, skipping the empty ones
        config.skipEmpty = false
        h.send(.configChanged(config))
        h.cmd("workspace-next")
        #expect(h.current == 2)
        h.cmd("workspace 1")
        h.cmd("workspace-prev")
        #expect(h.current == 9)
    }

    @Test func emptyWorkspaceSkippingIgnoresMinimisedWindows() {
        var h = Harness()
        h.open(1)
        h.cmd("workspace 2")
        h.open(2)
        h.send(.windowMinimised(2))
        h.cmd("workspace 1")
        #expect(h.cmd("workspace-next").visible.isEmpty)
    }

    @Test func stickyWindowsStayOnScreenOnEveryWorkspace() {
        var h = Harness()
        h.open(1)
        h.open(2, title: "Picture in Picture", frame: rect(1200, 700, 400, 225))
        #expect(h.info(2)?.isSticky == true)
        #expect(h.frame(2) == rect(1200, 700, 400, 225))
        let e = h.cmd("workspace 2")
        #expect(e.frames[2] == nil) // not parked
        #expect(e.frames[1] == rect(1679, 1049, 1680, 1050))
        #expect(h.frame(2) == rect(1200, 700, 400, 225))
        #expect(h.info(2)?.workspace == nil)
        h.open(3)
        // Still on top of each workspace's strip.
        #expect(h.readBack(3, col(0, 1680)).visible.isEmpty)
        #expect(h.cmd("toggle-full-width").raised == [[2]])
    }

    @Test func workspacesRecordTheirScreen() {
        let h = Harness()
        #expect(h.wm.workspaceList().map(\.screen) == Array(repeating: 1, count: 9))
        #expect(h.wm.workspaceList().map(\.number) == Array(1 ... 9))
    }

    @Test func aChangedScreenResendsEveryFrame() {
        var h = Harness()
        h.open(1)
        h.open(2)
        let bigger = Screen(id: 1, frame: rect(0, 0, 2000, 1200))
        let e = h.send(.screensChanged([bigger]))
        #expect(e.frames == [1: rect(0, 0, 1000, 1200), 2: rect(1000, 0, 1000, 1200)])
        // Even an unchanged screen: macOS may have moved windows meanwhile.
        #expect(h.send(.screensChanged([bigger])).setFrames.count == 2)
        // A screen that went away hands its workspaces to the one that's left.
        h.send(.screensChanged([Screen(id: 7, frame: laptop.frame)]))
        #expect(h.wm.workspaceList().allSatisfy { $0.screen == 7 })
    }
}

@Suite struct ScreenChangeTests {
    /// Three ½ columns with 2 and 3 in view.
    private func threeColumns() -> Harness {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        return h
    }

    @Test func aWiderScreenKeepsTheSameColumnsInView() {
        var h = threeColumns()
        #expect(h.wm.viewOffset(workspace: 1) == 840)
        let e = h.send(.screensChanged([Screen(id: 1, frame: rect(0, 0, 2000, 1200))]))
        #expect(e.frames[2] == rect(0, 0, 1000, 1200))
        #expect(e.frames[3] == rect(1000, 0, 1000, 1200))
        #expect(h.wm.viewOffset(workspace: 1) == 1000)
    }

    @Test func aShownDockRetilesIntoTheVisibleFrame() {
        var h = Harness()
        h.open(1)
        h.open(2)
        // The Dock on the left, 80 pt wide.
        let docked = Screen(id: 1, frame: laptop.frame, visibleFrame: rect(80, 0, 1600, 1050))
        let e = h.send(.screensChanged([docked]))
        #expect(e.frames == [1: rect(80, 0, 800, 1050), 2: rect(880, 0, 800, 1050)])
        // Hidden again: back to the whole screen.
        #expect(h.send(.screensChanged([laptop])).frames == [1: col(0, 840), 2: col(840, 840)])
    }

    @Test func aNarrowerScreenPullsTheStripBack() {
        var h = threeColumns()
        h.cmd("centre") // 3 in the middle, empty space on its right
        #expect(h.wm.viewOffset(workspace: 1) == 1260)
        h.send(.screensChanged([Screen(id: 1, frame: rect(0, 0, 1440, 900))]))
        // Scaled to 1080, then pulled back so 3 ends at the right edge.
        #expect(h.wm.viewOffset(workspace: 1) == 720)
        #expect(h.frame(3) == rect(720, 0, 720, 900))
    }

    /// Wake re-sends everything but moves nothing: a centred strip stays centred.
    @Test func theSameScreenAgainChangesNoTarget() {
        var h = threeColumns()
        h.cmd("centre")
        let before = h.wm.targetFrames
        let e = h.send(.screensChanged([laptop]))
        #expect(e.frames == before)
        #expect(h.wm.viewOffset(workspace: 1) == 1260)
    }

    @Test func floatingWindowsOffTheNewScreenComeBackOnIt() {
        var h = Harness()
        h.open(1)
        h.open(2, title: "Picture in Picture", frame: rect(1260, 800, 400, 225))
        h.open(3, resizable: false, frame: rect(0, 0, 400, 300)) // centred at (640, 375)
        let small = Screen(id: 1, frame: rect(0, 0, 1440, 900))
        h.send(.screensChanged([small]))
        #expect(h.frame(2) == rect(1040, 675, 400, 225))
        #expect(h.frame(3) == rect(640, 375, 400, 300)) // still inside: left where it is
    }
}

@Suite struct DraggingTests {
    @Test func draggingATiledWindowSnapsItBackToItsColumn() {
        var h = Harness()
        h.open(1)
        h.open(2)
        let before = h.frame(2)!
        let e = h.send(.frameReported(2, rect(100, 100, 800, 600), requested: nil))
        #expect(e.frames[2] == before)
        #expect(h.columns() == [[1], [2]])
        #expect(h.info(2)?.layout == .tiled)
        #expect(h.focused == 2)
    }

    @Test func draggingAStackedTiledWindowSnapsItBackToItsRow() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("focus left")
        h.cmd("consume")
        #expect(h.columns() == [[1, 2]])
        let before = h.frame(2)!
        let e = h.send(.frameReported(2, rect(400, 600, 800, 300), requested: nil))
        #expect(e.frames[2] == before)
        #expect(h.columns() == [[1, 2]])
        #expect(h.info(2)?.row == 1)
    }

    @Test func draggingAFloatingWindowStillMovesIt() {
        var h = Harness()
        h.open(1)
        h.open(2, resizable: false, frame: rect(0, 0, 400, 300))
        let e = h.send(.frameReported(2, rect(50, 60, 400, 300), requested: nil))
        #expect(e.setFrames.isEmpty)
        #expect(h.frame(2) == rect(50, 60, 400, 300))
        #expect(h.info(2)?.layout == .floating)
    }
}

@Suite struct FloatingTests {
    @Test func fixedSizeWindowsFloatAndOpenCentred() {
        var h = Harness()
        h.open(1)
        let e = h.open(2, resizable: false, frame: rect(0, 0, 400, 300))
        #expect(h.info(2)?.layout == .floating)
        #expect(h.columns() == [[1]])
        #expect(e.frames[2] == rect(640, 375, 400, 300))
        #expect(e.frames[1] == nil) // the strip doesn't change
        #expect(h.focused == 2)
    }

    @Test func nonStandardWindowsAreNotManaged() {
        var h = Harness()
        h.open(1)
        let e = h.open(2, subrole: "AXUnknown")
        #expect(e.visible.isEmpty)
        #expect(!h.wm.knows(2))
        #expect(h.send(.focusChanged(2)).visible.isEmpty)
    }

    @Test func aRuleNamingASubroleOptsItIn() {
        var config = WMConfig()
        config.rules = [WMRule(bundleID: "com.example", subrole: "AXDialog")]
        var h = Harness(config)
        h.open(1, bundle: "com.example", subrole: "AXDialog")
        #expect(h.info(1)?.layout == .floating) // dialogs float unless the rule says tile
        h.open(2, bundle: "com.other", subrole: "AXDialog")
        #expect(!h.wm.knows(2))
    }

    @Test func toggleFloatMovesAWindowOutOfTheStripAndBack() {
        var h = Harness()
        h.open(1)
        h.open(2, frame: rect(0, 0, 600, 400))
        let out = h.cmd("toggle-float")
        #expect(h.columns() == [[1]])
        #expect(out.frames[2] == rect(540, 325, 600, 400))
        #expect(out.frames[1] == col(0, 1680))
        #expect(h.focused == 2)
        // Move it, then tile it again: a new column right of the active one.
        h.send(.frameReported(2, rect(100, 100, 600, 400), requested: nil))
        h.cmd("toggle-float")
        #expect(h.columns() == [[1], [2]])
        #expect(h.frame(2) == col(840, 840))
        // Floating again goes back to where you left it.
        h.cmd("toggle-float")
        #expect(h.frame(2) == rect(100, 100, 600, 400))
    }

    @Test func floatingWindowsKeepTheirFramePerWorkspace() {
        var h = Harness()
        h.open(1, resizable: false, frame: rect(0, 0, 400, 300))
        h.send(.frameReported(1, rect(50, 60, 400, 300), requested: nil)) // dragged
        h.cmd("workspace 2")
        #expect(h.frame(1) == rect(1679, 1049, 400, 300))
        // A late read-back of the parking move doesn't count as a drag.
        h.cmd("workspace 1")
        h.send(.frameReported(1, rect(1679, 1018, 400, 300), requested: rect(1679, 1049, 400, 300)))
        #expect(h.frame(1) == rect(50, 60, 400, 300))
    }

    @Test func floatingWindowsAreRaisedAfterLayoutChanges() {
        var h = Harness()
        h.open(1)
        h.open(2, resizable: false)
        h.open(3, resizable: false)
        h.cmd("focus left") // from floating: back to the strip
        #expect(h.focused == 1)
        let e = h.open(4)
        // After the frames and the focus, floating windows go back on top, in order.
        #expect(e.raised == [[2, 3]])
        let frameIndex = e.firstIndex { if case .setFrame = $0 { true } else { false } }!
        let raiseIndex = e.firstIndex { if case .raiseFloating = $0 { true } else { false } }!
        #expect(frameIndex < raiseIndex)
    }

    @Test func theFocusedFloatingWindowIsRaisedLast() {
        var h = Harness()
        h.open(1)
        h.open(2, resizable: false)
        h.open(3, resizable: false)
        h.cmd("focus-window 2")
        let e = h.cmd("workspace 2")
        let back = h.cmd("workspace 1")
        #expect(e.raised.isEmpty)
        #expect(back.raised == [[3, 2]])
    }

    @Test func toggleStickyFloatsAndUnsticks() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("toggle-sticky")
        #expect(h.info(2)?.isSticky == true)
        #expect(h.info(2)?.layout == .floating)
        #expect(h.columns() == [[1]])
        h.cmd("workspace 3")
        h.cmd("focus-window 2") // sticky: focusable here without switching
        #expect(h.current == 3)
        h.cmd("toggle-sticky")
        #expect(h.info(2)?.isSticky == false)
        #expect(h.floating(3) == [2])
    }
}

@Suite struct RuleTests {
    @Test func pictureInPictureFloatsAndIsSticky() {
        var h = Harness()
        h.open(1, title: "Picture-in-picture")
        #expect(h.info(1)?.isSticky == true && h.info(1)?.layout == .floating)
    }

    @Test func thePictureInPictureRuleCanBeTurnedOff() {
        var config = WMConfig()
        config.pictureInPictureRule = false
        var h = Harness(config)
        h.open(1, title: "Picture in Picture")
        #expect(h.info(1)?.layout == .tiled)
        #expect(h.info(1)?.isSticky == false)
    }

    @Test func bitwardenPasskeyFloats() {
        var h = Harness()
        h.open(1, bundle: "net.imput.helium", title: "Bitwarden")
        #expect(h.info(1)?.layout == .floating)
        #expect(h.info(1)?.isSticky == false)
    }

    @Test func theBitwardenPasskeyRuleCanBeTurnedOff() {
        var config = WMConfig()
        config.bitwardenPasskeyRule = false
        var h = Harness(config)
        h.open(1, bundle: "net.imput.helium", title: "Bitwarden")
        #expect(h.info(1)?.layout == .tiled)
    }

    @Test func aTileRuleOverridesAutoFloat() {
        var config = WMConfig()
        config.rules = [WMRule(bundleID: "com.mitchellh.ghostty", layout: .tile)]
        var h = Harness(config)
        h.open(1, bundle: "com.mitchellh.ghostty", resizable: false)
        #expect(h.info(1)?.layout == .tiled)
    }

    @Test func everyConditionMustMatch() {
        var config = WMConfig()
        config.rules = [WMRule(bundleID: "dev.t3", titlePattern: "^T3 Code", layout: .float)]
        var h = Harness(config)
        h.open(1, bundle: "dev.t3", title: "T3 Code — teacup")
        h.open(2, bundle: "dev.t3", title: "Settings")
        h.open(3, bundle: "dev.other", title: "T3 Code")
        #expect(h.info(1)?.layout == .floating)
        #expect(h.info(2)?.layout == .tiled)
        #expect(h.info(3)?.layout == .tiled)
    }

    @Test func laterRulesOverrideEarlierOnes() {
        var config = WMConfig()
        config.rules = [
            WMRule(bundleID: "a", layout: .float, workspace: 2),
            WMRule(bundleID: "a", layout: .tile),
            // A user rule can undo the built-in PiP rule.
            WMRule(titlePattern: "Picture", sticky: false),
        ]
        var h = Harness(config)
        h.open(1, bundle: "a")
        #expect(h.info(1)?.layout == .tiled)
        #expect(h.info(1)?.workspace == 2)
        h.open(2, title: "Picture in Picture")
        #expect(h.info(2)?.isSticky == false)
        #expect(h.info(2)?.layout == .floating)
    }
}

@Suite struct FocusLeftBehindTests {
    /// Three windows a sync found: only the focused one has ever had focus.
    private func synced(_ list: [WindowFacts], focused: WindowID?, _ config: WMConfig = WMConfig()) -> Harness {
        var h = Harness(config)
        h.send(.syncWindows(list, focused: focused))
        return h
    }

    @Test(arguments: [true, false]) func movingAWindowAwayLeavesFocusOnItsNeighbour(follow: Bool) {
        var config = WMConfig()
        config.followMovedWindow = follow
        var h = synced([facts(1), facts(2), facts(3)], focused: 1, config)
        h.cmd("move-to-workspace 2")
        #expect(h.current == (follow ? 2 : 1))
        let e = h.cmd("workspace 1")
        #expect(h.focused == 2)
        #expect(!e.clearsFocus)
        h.cmd("focus right")
        #expect(h.focused == 3)
    }

    @Test func focusFindsAColumnWhenNoTiledWindowHasHadFocus() {
        var h = synced([facts(1, resizable: false), facts(2)], focused: 1)
        #expect(h.focused == 1)
        h.cmd("focus left")
        #expect(h.focused == 2)
    }
}
