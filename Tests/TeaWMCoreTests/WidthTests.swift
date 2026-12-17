import Foundation
import TeaWMCore
import Testing

@Suite struct WidthTests {
    @Test func cycleWidthStepsThroughThePresetsAndCountsAsYours() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("cycle-width")
        #expect(h.width(1) == SavedWidth(.fraction(2.0 / 3), .user))
        #expect(h.frame(2)?.width == 1120)
        h.cmd("cycle-width")
        #expect(h.width(1)?.spec == .fraction(1.0 / 3))
        #expect(h.frame(2)?.width == 560)
        h.cmd("cycle-width")
        #expect(h.width(1)?.spec == .fraction(0.5))
    }

    @Test func cycleWidthFromFullWidthGoesToTheFirstPreset() {
        var config = WMConfig()
        config.widthPresets = [0.5] // your config
        var h = Harness(config)
        h.open(1)
        h.cmd("cycle-width")
        #expect(h.width(0) == SavedWidth(.fraction(0.5), .user))
        h.cmd("cycle-width")
        #expect(h.width(0) == SavedWidth(.fraction(0.5), .user))
    }

    @Test func toggleFullWidthRemembersThePreviousWidth() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("cycle-width")
        h.cmd("cycle-width") // ⅓, yours
        h.cmd("toggle-full-width")
        #expect(h.width(1) == SavedWidth(.full, .user))
        #expect(h.frame(2) == col(0, 1680))
        h.cmd("toggle-full-width")
        #expect(h.width(1) == SavedWidth(.fraction(1.0 / 3), .user))
    }

    @Test func toggleFullWidthBackRestoresAnAutoWidthAsAuto() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("toggle-full-width")
        h.cmd("toggle-full-width")
        #expect(h.width(1) == SavedWidth(.fraction(0.5), .auto))
    }

    @Test func fillScreenIsItsOwnStateAndToggles() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("fill-screen")
        #expect(h.width(1) == SavedWidth(.fill, .user))
        h.cmd("toggle-full-width") // fill → full keeps the width from before both
        #expect(h.width(1)?.spec == .full)
        h.cmd("toggle-full-width")
        #expect(h.width(1) == SavedWidth(.fraction(0.5), .auto))
        h.cmd("fill-screen")
        h.cmd("fill-screen")
        #expect(h.width(1) == SavedWidth(.fraction(0.5), .auto))
    }

    @Test func closingBackToOneWindowMakesItFullWidth() {
        var h = Harness()
        h.open(1)
        h.open(2)
        let e = h.close(2)
        #expect(e.frames == [1: col(0, 1680)])
        #expect(h.width(0) == SavedWidth(.full, .auto))
    }

    @Test func closingBackToTwoMakesBothHalves() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.open(3)
        h.cmd("focus left")
        h.cmd("toggle-full-width")
        h.cmd("toggle-full-width") // back to an auto ½
        h.close(1)
        #expect(h.width(0)?.spec == .fraction(0.5))
        #expect(h.width(1)?.spec == .fraction(0.5))
        #expect(h.frame(2) == col(0, 840))
        #expect(h.frame(3) == col(840, 840))
    }

    @Test func yourWidthsSurviveTheAutoRule() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("cycle-width") // 2 is ⅔, yours
        h.open(3)
        #expect(h.width(1) == SavedWidth(.fraction(2.0 / 3), .user))
        #expect(h.width(2) == SavedWidth(.fraction(0.5), .auto))
        h.close(3)
        #expect(h.width(1)?.spec == .fraction(2.0 / 3))
        h.close(1)
        // One window left, but you set its width: it stays ⅔.
        #expect(h.width(0) == SavedWidth(.fraction(2.0 / 3), .user))
        #expect(h.frame(2)?.width == 1120)
    }

    @Test func aFixedNewColumnWidthTurnsTheRuleOff() {
        var config = WMConfig()
        config.newColumnWidth = .fraction(0.5)
        var h = Harness(config)
        h.open(1)
        #expect(h.frame(1) == col(0, 840))
        h.open(2)
        h.open(3)
        h.close(3)
        h.close(2)
        #expect(h.frame(1) == col(0, 840))
    }

    @Test func aWindowThatRefusesItsWidthWidensItsColumnOnce() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("focus left")
        // 1 has a minimum width of 900 (3.4).
        let e = h.readBack(1, col(0, 900))
        // 1 already is that wide, so only its neighbour moves (and is left partly visible).
        #expect(e.frames == [2: col(900, 840)])
        // The read-backs agree with what was sent: nothing more happens.
        #expect(h.readBack(1, col(0, 900)).setFrames.isEmpty)
        #expect(h.readBack(2, col(900, 840)).setFrames.isEmpty)
    }

    @Test func aRefusedWidthIsRetriedWhenTheWidthChanges() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("focus left")
        h.readBack(1, col(0, 900))
        h.cmd("cycle-width") // ⅔ = 1120 is wider anyway
        #expect(h.frame(1) == col(0, 1120))
        h.cmd("cycle-width") // ⅓: asked again, and refused again
        #expect(h.frame(1) == col(0, 560))
        h.readBack(1, col(0, 900))
        #expect(h.frame(1) == col(0, 900))
    }

    @Test func narrowerOrMisplacedReportsAreIgnored() {
        var h = Harness()
        h.open(1)
        h.open(2)
        #expect(h.readBack(1, col(0, 700)).setFrames.isEmpty)
        #expect(h.readBack(2, rect(850, 30, 840, 1000)).setFrames.isEmpty)
        #expect(h.frame(2) == col(840, 840))
    }

    @Test func aLateReadBackOfAnOlderRequestDoesNotWidenTheColumn() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("toggle-full-width")
        let fullRequest = h.applied[2]!
        h.cmd("toggle-full-width")
        // The read-back of the full-width request arrives after the ½ one was sent.
        let e = h.send(.frameReported(2, fullRequest, requested: fullRequest))
        #expect(e.setFrames.isEmpty)
        #expect(h.frame(2)?.width == 840)
        // Dragging a tiled window wider doesn't change the layout: it snaps back.
        let before = h.frame(2)
        let drag = h.send(.frameReported(2, col(0, 1000), requested: nil))
        #expect(drag.frames[2] == before)
        #expect(h.frame(2)?.width == 840)
    }
}
