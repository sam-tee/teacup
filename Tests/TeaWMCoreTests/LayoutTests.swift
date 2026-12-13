import Foundation
import TeaWMCore
import Testing

@Suite struct LayoutTests {
    @Test func firstWindowIsFullWidthAndFocused() {
        var h = Harness()
        let e = h.open(1)
        #expect(e.frames == [1: col(0, 1680)])
        #expect(e.focused == [1])
        #expect(h.focused == 1)
        #expect(h.width(0) == SavedWidth(.full, .auto))
    }

    @Test func secondWindowMakesBothHalves() {
        var h = Harness()
        h.open(1)
        let e = h.open(2)
        #expect(e.frames == [1: col(0, 840), 2: col(840, 840)])
        #expect(h.columns() == [[1], [2]])
    }

    @Test func thirdWindowOpensAtHalfAndScrollsMinimally() {
        var h = Harness()
        h.open(1)
        h.open(2)
        let e = h.open(3)
        // The third column is ½ and lands off the right edge, so the strip scrolls by one
        // column; the first, now fully off-screen, sits at a 1 pt sliver on the left.
        #expect(e.frames == [1: col(-839, 840), 2: col(0, 840), 3: col(840, 840)])
        #expect(h.wm.viewOffset(workspace: 1) == 840)
        #expect(h.width(0) == SavedWidth(.fraction(0.5), .auto))
    }

    @Test func newColumnOpensRightOfTheFocusedOne() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("focus left")
        h.open(3)
        #expect(h.columns() == [[1], [3], [2]])
        #expect(h.focused == 3)
    }

    @Test func columnsArePlacedWithGapsAndPadding() {
        var config = WMConfig()
        config.gaps = 10
        config.outerPadding = 20
        var h = Harness(config)
        h.open(1)
        #expect(h.frame(1) == rect(20, 20, 1640, 1010))
        h.open(2)
        // Two halves and the gap between them exactly fill the padded area.
        #expect(h.frame(1) == rect(20, 20, 815, 1010))
        #expect(h.frame(2) == rect(845, 20, 815, 1010))
    }

    @Test func stackedWindowsShareTheHeightEqually() {
        var config = WMConfig()
        config.gaps = 10
        var h = Harness(config)
        h.open(1)
        h.open(2)
        h.open(3)
        h.cmd("focus left")
        h.cmd("focus left")
        h.cmd("consume")
        #expect(h.columns() == [[1, 2], [3]])
        let a = h.frame(1)!, b = h.frame(2)!
        #expect(a.height == 520 && b.height == 520)
        #expect(a.minY == 0 && b.minY == 530)
        #expect(a.minX == b.minX && a.width == b.width)
    }

    @Test func partlyVisibleColumnsStayWhereTheyAre() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.open(3) // view: [2][3], 1 is a sliver
        h.cmd("focus left") // 2 is fully visible: no scrolling
        #expect(h.wm.viewOffset(workspace: 1) == 840)
        h.cmd("cycle-width") // ½ → ⅔
        #expect(h.frame(2) == col(0, 1120))
        // 3 now overhangs the right edge and is left partly visible, not scrolled or slivered.
        #expect(h.frame(3) == col(1120, 840))
    }

    @Test func fullyOffScreenColumnsSitAtASliverOnEitherSide() {
        var h = Harness()
        for id: WindowID in 1 ... 4 { h.open(id) }
        // View shows 3 and 4; 1 and 2 are off the left.
        #expect(h.frame(1) == col(-839, 840))
        #expect(h.frame(2) == col(-839, 840))
        h.cmd("focus left")
        h.cmd("focus left")
        h.cmd("focus left")
        // Scrolled back to the start: 3 and 4 are off the right, 1 pt showing.
        #expect(h.frame(1) == col(0, 840))
        #expect(h.frame(3) == col(1679, 840))
        #expect(h.frame(4) == col(1679, 840))
    }

    @Test func centrePutsTheColumnInTheMiddle() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("focus left")
        let e = h.cmd("centre")
        #expect(e.frames[1] == col(420, 840))
        #expect(e.frames[2] == col(1260, 840))
        #expect(h.wm.viewOffset(workspace: 1) == -420)
    }

    @Test func hiddenWorkspacesParkInTheBottomRightCornerKeepingTheirSize() {
        var h = Harness()
        h.open(1)
        h.open(2)
        let e = h.cmd("workspace 2")
        #expect(e.frames == [1: rect(1679, 1049, 840, 1050), 2: rect(1679, 1049, 840, 1050)])
        // Back again: a move, not a resize.
        let back = h.cmd("workspace 1")
        #expect(back.frames == [1: col(0, 840), 2: col(840, 840)])
    }

    @Test func macOSClampingAParkedWindowIsNotFought() {
        var h = Harness()
        h.open(1)
        h.cmd("workspace 2")
        // macOS pushes it up by its title-bar height (spike 2).
        let report = h.readBack(1, rect(1679, 1018, 1680, 1050))
        #expect(report.setFrames.isEmpty)
        h.open(2)
        h.open(3)
        #expect(h.send(.reapply).frames[1] == rect(1679, 1049, 1680, 1050)) // only an explicit reapply resends
        let later = h.cmd("focus left")
        #expect(later.frames[1] == nil)
    }

    @Test func onlyWindowsWhoseTargetChangedGetFrames() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.open(3)
        // Focusing a visible column moves nothing.
        #expect(h.cmd("focus left").setFrames.isEmpty)
        // A fourth opens right of 2 and fits without scrolling: 3 is pushed off to a sliver,
        // while 1 (already a sliver) and 2 stay put and get nothing.
        let e = h.open(4)
        #expect(e.frames == [3: col(1679, 840), 4: col(840, 840)])
    }

    @Test func fillScreenCoversTheWholeDisplayUnlikeFullWidth() {
        let withMenuBar = Screen(id: 1, frame: rect(0, 0, 1680, 1050), visibleFrame: rect(0, 25, 1680, 1025))
        var h = Harness(screens: [withMenuBar])
        h.open(1)
        h.open(2)
        h.cmd("toggle-full-width")
        #expect(h.frame(2) == rect(0, 25, 1680, 1025))
        h.cmd("toggle-full-width")
        h.cmd("fill-screen")
        #expect(h.frame(2) == rect(0, 0, 1680, 1050))
        #expect(h.width(1) == SavedWidth(.fill, .user))
    }

    @Test func fillScreenMatchesFullWidthWhenNothingIsVisible() {
        var a = Harness()
        a.open(1)
        a.open(2)
        var b = a
        a.cmd("toggle-full-width")
        b.cmd("fill-screen")
        #expect(a.frame(2) == b.frame(2))
        #expect(a.width(1)?.spec == .full && b.width(1)?.spec == .fill)
    }

    @Test func closingAColumnDoesNotLeaveEmptySpaceOnTheRight() {
        var h = Harness()
        for id: WindowID in 1 ... 3 { h.open(id) }
        h.close(3)
        // Two halves fill the screen again rather than staying scrolled.
        #expect(h.frame(1) == col(0, 840))
        #expect(h.frame(2) == col(840, 840))
    }

    @Test func aColumnWiderThanTheScreenIsAlignedToItsLeftEdge() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("focus left")
        h.readBack(1, col(0, 1800)) // refuses to be narrower than 1800
        h.cmd("focus right")
        h.cmd("focus left")
        #expect(h.frame(1) == col(0, 1800))
        #expect(h.wm.viewOffset(workspace: 1) == 0)
    }

    @Test func effectsComeInApplyOrderWithTheSaveLast() {
        var h = Harness()
        h.open(1)
        h.open(2, resizable: false)
        let e = h.open(3)
        let kinds = e.map { effect -> String in
            switch effect {
            case .setFrame: "frame"
            case .focus: "focus"
            case .raiseFloating: "raise"
            case .warpPointer: "warp"
            case .save: "save"
            default: "other"
            }
        }
        #expect(kinds == ["frame", "frame", "focus", "raise", "warp", "save"])
    }
}
