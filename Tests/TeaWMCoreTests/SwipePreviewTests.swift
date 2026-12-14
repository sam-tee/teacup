import Foundation
import TeaWMCore
import Testing

// The swipe preview's model (design 4.2): what it draws and where it says a step will land.
// The preview must never disagree with the swipe, so every target is checked against running
// the same command for real.

/// The laptop, with a menu bar, and a monitor to its right.
private let panel = Screen(id: 1, frame: rect(0, 0, 1680, 1050), visibleFrame: rect(0, 25, 1680, 1025), isBuiltIn: true)
private let monitor = Screen(id: 2, frame: rect(1680, 0, 2560, 1440))

private func command(_ text: String) -> Command {
    guard case .success(let c) = Command.parse(text) else { fatalError("bad command \(text)") }
    return c
}

/// Where the model says `text` would take focus, asked without running it.
private func predicted(_ h: Harness, _ text: String) -> SwipeTarget {
    h.wm.swipeTarget(after: command(text), at: h.time + 1)
}

/// Where running `text` really takes focus, on a copy of the harness.
private func actual(_ h: Harness, _ text: String) -> SwipeTarget {
    var copy = h
    copy.cmd(text)
    return copy.wm.swipeTarget
}

/// Three windows: two half columns, then a third, scrolled to.
private func threeColumns() -> Harness {
    var h = Harness()
    h.open(1, title: "Notes")
    h.open(2)
    h.open(3)
    return h
}

@Suite struct SwipePreviewModelTests {
    @Test func theStripMapMatchesTheFrames() throws {
        let h = threeColumns()
        let map = try #require(h.wm.stripMap())
        #expect(map.workspace == 1)
        #expect(map.viewWidth == 1680 && map.viewHeight == 1050)
        #expect(map.columns.map { $0.windows.map(\.id) } == [[1], [2], [3]])
        #expect(map.columns[0].windows[0] == StripMap.Window(id: 1, pid: 10, title: "Notes"))
        // Strip x is screen x plus the scroll position; column 0 is scrolled out to a sliver.
        let offset = h.wm.viewOffset(workspace: 1)
        for (c, id) in [(1, WindowID(2)), (2, 3)] {
            let f = try #require(h.frame(id))
            #expect(map.columns[c].x == f.x + offset && map.columns[c].width == f.width, "column \(c)")
        }
        #expect(map.columns[0].x == 0 && map.columns[0].width == 840)
        #expect(map.end == 2520)
    }

    @Test func stackedWindowsShareTheirColumn() throws {
        var h = threeColumns()
        h.cmd("focus left")
        h.cmd("consume")
        let map = try #require(h.wm.stripMap())
        #expect(map.columns.map { $0.windows.map(\.id) } == [[1], [2, 3]])
    }

    @Test func targetsAreWhatTheCommandDoes() {
        let h = threeColumns()
        #expect(h.wm.swipeTarget == SwipeTarget(workspace: 1, column: 2, viewOffset: 840))
        for text in ["focus left", "focus right", "workspace-next", "workspace-prev"] {
            #expect(predicted(h, text) == actual(h, text), "\(text)")
        }
        #expect(predicted(h, "focus left") == SwipeTarget(workspace: 1, column: 1, viewOffset: 840))
    }

    /// At the end of the strip a step goes nowhere, and the preview says so.
    @Test func atAnEdgeTheTargetStaysPut() {
        let h = threeColumns()
        #expect(predicted(h, "focus right") == h.wm.swipeTarget)
    }

    /// From a floating window, any direction goes back to the strip's active column.
    @Test func fromAFloatingWindowTheStepGoesToTheActiveColumn() {
        var h = threeColumns()
        h.cmd("focus left")
        h.open(4)
        h.cmd("toggle-float")
        #expect(h.wm.swipeTarget.column == nil)
        #expect(predicted(h, "focus right") == actual(h, "focus right"))
        #expect(predicted(h, "focus right").column == 1)
    }

    /// Asking is free of side effects: the model, its frames and its saved layout stay as they were.
    @Test func askingChangesNothing() {
        let h = threeColumns()
        let (snapshot, frames, now) = (h.wm.snapshot(), h.wm.targetFrames, h.wm.swipeTarget)
        for text in ["focus left", "workspace-next", "move-to-workspace 4"] {
            _ = h.wm.swipeTarget(after: command(text), at: h.time + 1)
        }
        #expect(h.wm.snapshot() == snapshot)
        #expect(h.wm.targetFrames == frames)
        #expect(h.wm.swipeTarget == now)
    }

    @Test func workspaceStepsSkipEmptyOnesAndStopAtTheEnds() {
        var h = threeColumns()
        h.cmd("move-to-workspace 4")
        h.cmd("workspace 1")
        #expect(predicted(h, "workspace-next").workspace == 4)
        #expect(predicted(h, "workspace-prev").workspace == 1)
        let map = h.wm.workspaceMap()
        #expect(map.map(\.number) == Array(1 ... 9))
        #expect(map.map(\.isEmpty) == [false, true, true, false, true, true, true, true, true])
        #expect(map[0].pids == [10, 20])
        #expect(map[3].pids == [30])
    }

    /// With two displays, next and previous skip what the other display shows or has pinned
    /// (4.6), and the list marks both.
    @Test func otherDisplaysWorkspacesAreMarked() {
        var config = WMConfig()
        config.pins = [2: .external, 6: .external]
        config.skipEmpty = false
        let h = Harness(config, screens: [panel, monitor])
        let map = h.wm.workspaceMap()
        #expect(map[1].isShownElsewhere && map[1].isPinnedElsewhere)
        #expect(!map[5].isShownElsewhere && map[5].isPinnedElsewhere)
        #expect(map.filter(\.isShownElsewhere).map(\.number) == [2])
        #expect(map.filter(\.isPinnedElsewhere).map(\.number) == [2, 6])
        #expect(predicted(h, "workspace-next").workspace == 3)
        #expect(h.wm.focusedScreen?.id == 1)
    }
}

/// A strip of two half columns and a full-width stacked one on a 1680×1050 view.
private let strip = StripMap(workspace: 1, columns: [
    StripMap.Column(x: 0, width: 840, windows: [StripMap.Window(id: 1, pid: 10)]),
    StripMap.Column(x: 840, width: 840, windows: [StripMap.Window(id: 2, pid: 20)]),
    StripMap.Column(x: 1680, width: 1680, windows: [StripMap.Window(id: 3, pid: 30), StripMap.Window(id: 4, pid: 30)]),
], viewWidth: 1680, viewHeight: 1050)

private func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }

@Suite struct MiniMapTests {
    @Test func scalesTheStripIntoTheLimitKeepingProportions() {
        let m = MiniMap(strip, views: [0], fitting: Size(width: 520, height: 104))
        // Height is the tighter limit here: 104 / 1050.
        #expect(close(m.scale, 104.0 / 1050))
        #expect(m.size == Size(width: (3360 * m.scale).rounded(), height: 104))
        #expect(m.size.width <= 520)
        // Columns in proportion to their widths, less the spacing, centred on their place.
        #expect(close(m.columns[0].width, 840 * m.scale - 3))
        #expect(close(m.columns[2].width, 1680 * m.scale - 3))
        #expect(close(m.columns[1].x, 840 * m.scale + 1.5))
        #expect(m.columns.allSatisfy { $0.y == 0 && $0.height == 104 })
    }

    @Test func stackedWindowsSplitTheColumnTopToBottom() {
        let m = MiniMap(strip, views: [0], fitting: Size(width: 520, height: 104))
        #expect(m.windows.map(\.count) == [1, 1, 2])
        let (top, bottom) = (m.windows[2][0], m.windows[2][1])
        #expect(close(top.height, (104 - 3) / 2) && close(bottom.height, top.height))
        #expect(top.y == 0 && close(bottom.y, top.height + 3))
        #expect(top.x == m.columns[2].x && top.width == m.columns[2].width)
    }

    @Test func theViewportFollowsTheScrollPosition() {
        let m = MiniMap(strip, views: [0, 840], fitting: Size(width: 520, height: 104))
        #expect(m.viewport(at: 0) == Rect(x: 0, y: 0, width: 1680 * m.scale, height: 104))
        #expect(close(m.viewport(at: 840).x, 840 * m.scale))
    }

    /// A strip narrower than the view, or a view scrolled left of it (centred), still fits.
    @Test func theMapCoversEveryViewAsked() {
        let one = StripMap(workspace: 1, columns: [strip.columns[0]], viewWidth: 1680, viewHeight: 1050)
        let wide = MiniMap(one, views: [0], fitting: Size(width: 520, height: 400))
        #expect(close(wide.scale, 520.0 / 1680)) // the view, not the half column, sets the width
        let left = MiniMap(one, views: [-420], fitting: Size(width: 520, height: 400))
        #expect(left.origin == -420)
        #expect(close(left.columns[0].x, 420 * left.scale + 1.5))
        #expect(left.viewport(at: -420).x == 0)
    }

    @Test func anEmptyStripIsJustTheView() {
        let empty = StripMap(workspace: 1, columns: [], viewWidth: 1680, viewHeight: 1050)
        let m = MiniMap(empty, views: [0], fitting: Size(width: 520, height: 104))
        #expect(m.columns.isEmpty && m.windows.isEmpty)
        #expect(abs(m.viewport(at: 0).width - m.size.width) < 1)
    }

    @Test func placedCentredNearTheBottomOfTheVisibleFrame() {
        let r = MiniMap.placement(Size(width: 300, height: 80), on: panel, margin: 56)
        #expect(r == Rect(x: 690, y: 1050 - 56 - 80, width: 300, height: 80))
        let there = MiniMap.placement(Size(width: 300, height: 80), on: monitor, margin: 56)
        #expect(there.midX == monitor.frame.midX && there.maxY == 1440 - 56)
    }
}
