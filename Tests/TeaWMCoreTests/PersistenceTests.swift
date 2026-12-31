import Foundation
import TeaWMCore
import Testing

@Suite struct HomeWorkspaceTests {
    private var zedHome: WMConfig {
        var c = WMConfig()
        c.rules = [WMRule(bundleID: "dev.zed.Zed", workspace: 2)]
        return c
    }

    @Test func aNewWindowGoesToItsHomeWorkspaceWithoutTakingYouThere() {
        var h = Harness(zedHome)
        h.open(1)
        let e = h.open(2, bundle: "dev.zed.Zed")
        #expect(h.current == 1)
        #expect(h.focused == 1)
        #expect(h.columns(2) == [[2]])
        #expect(e.frames[2] == rect(1679, 1049, 1680, 1050)) // parked, at its full width
        #expect(e.focused.isEmpty)
        // It's what you find focused there.
        #expect(h.cmd("workspace 2").focused == [2])
        // If macOS focuses it (you launched it), you follow.
        h.cmd("workspace 1")
        h.send(.focusChanged(2))
        #expect(h.current == 2)
    }

    @Test func theSameAppAlreadyHereKeepsTheNewWindowHere() {
        var h = Harness(zedHome)
        h.open(1, bundle: "dev.zed.Zed")
        h.cmd("workspace 2")
        h.cmd("move-to-workspace 1") // you moved it: it's never pulled back
        h.open(2, bundle: "dev.zed.Zed")
        #expect(h.current == 1)
        #expect(h.columns(1) == [[1], [2]])
        #expect(h.columns(2).isEmpty)
    }

    @Test func homingHappensOncePerWindowEvenAcrossRestarts() throws {
        var h = Harness(zedHome)
        h.open(1)
        h.open(2, bundle: "dev.zed.Zed")
        h.cmd("focus-window 2")
        h.cmd("move-to-workspace 5")
        // A restart whose saved layout has lost track of 2 (say it was written before the
        // move), but still remembers it was handled.
        var snap = h.wm.snapshot()
        snap.workspaces[4].columns = []
        snap.current = 1
        var r = Harness(zedHome, snapshot: snap)
        r.send(.syncWindows([facts(1), facts(2, bundle: "dev.zed.Zed")], focused: 1))
        #expect(r.info(2)?.workspace == 1) // joined the current workspace, not sent home
    }

    @Test func stickyWindowsAreNeverHomed() {
        var config = WMConfig()
        config.rules = [WMRule(bundleID: "pip", sticky: true, workspace: 4)]
        var h = Harness(config)
        h.open(1, bundle: "pip")
        #expect(h.info(1)?.isSticky == true)
        #expect(h.info(1)?.workspace == nil)
        #expect(h.frame(1) != nil && h.focused == 1)
    }

    @Test func theHandledSetIsSavedAndPrunedWhenWindowsClose() {
        var h = Harness(zedHome)
        h.open(1)
        let e = h.open(2, bundle: "dev.zed.Zed")
        #expect(e.saves.last?.handled == [WindowKey(id: 1, pid: 10), WindowKey(id: 2, pid: 20)])
        h.close(2)
        #expect(h.wm.snapshot().handled == [WindowKey(id: 1, pid: 10)])
    }

    @Test func aHomedWindowMacOSFocusesTakesYouAlongWhicheverEventComesFirst() {
        var h = Harness(zedHome)
        h.open(1)
        // Focus first, creation second.
        #expect(h.send(.focusChanged(2), after: 0.01).isEmpty)
        let e = h.send(.windowAppeared(facts(2, bundle: "dev.zed.Zed")), after: 0.01)
        #expect(h.current == 2)
        #expect(h.focused == 2)
        #expect(e.frames[2] == col(0, 1680))
        #expect(e.focused.isEmpty) // macOS already focused it
    }
}

@Suite struct PersistenceTests {
    /// A varied layout: a stack, your widths, floating and sticky windows, a minimised one,
    /// a tab group and a second workspace.
    private func busy() -> Harness {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.open(3)
        h.cmd("consume") // no-op at the end; 3 stays
        h.cmd("focus left")
        h.cmd("consume") // [1] [2 3]
        h.cmd("cycle-width")
        h.open(4, resizable: false, frame: rect(0, 0, 400, 300))
        h.send(.frameReported(4, rect(10, 20, 400, 300), requested: nil)) // dragged
        h.open(5, title: "Picture in Picture", frame: rect(1200, 700, 400, 225))
        h.open(6)
        h.send(.windowMinimised(6))
        h.open(10, pid: 7)
        h.send(.tabSwitched(facts(11, pid: 7, frame: h.frame(10)!)))
        h.cmd("workspace 3")
        h.open(8)
        h.cmd("workspace 1")
        h.cmd("focus-window 2")
        return h
    }

    private var liveWindows: [WindowFacts] {
        [facts(1), facts(2), facts(3), facts(4, resizable: false), facts(5, title: "Picture in Picture"),
         facts(6, minimised: true), facts(11, pid: 7), facts(8)]
    }

    @Test func aSaveIsEmittedOnlyWhenTheLayoutChanges() {
        var h = Harness()
        #expect(h.open(1).saves.count == 1)
        #expect(h.send(.focusChanged(1), after: 0.05).saves.isEmpty)
        #expect(h.send(.titleChanged(1, "new title")).saves.isEmpty) // titles aren't saved
        #expect(h.send(.pointerMoved(Point(x: 5, y: 5))).saves.isEmpty)
        #expect(h.open(2).saves.count == 1)
    }

    @Test func theSnapshotRoundTripsThroughJSON() throws {
        let h = busy()
        let snap = h.wm.snapshot()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(snap)
        #expect(try JSONDecoder().decode(WMSnapshot.self, from: data) == snap)
        // Widths read like the config: a number, or "full" / "fill".
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"source\":\"user\",\"spec\":0.666"))
        #expect(text.contains("\"source\":\"auto\",\"spec\":\"full\""))
    }

    @Test func restoringReproducesTheLayout() throws {
        let h = busy()
        let data = try JSONEncoder().encode(h.wm.snapshot())
        var r = Harness(snapshot: try JSONDecoder().decode(WMSnapshot.self, from: data))
        let e = r.send(.syncWindows(liveWindows, focused: 8))
        #expect(r.current == 1)
        #expect(r.focused == 2) // the saved focus wins over macOS's
        #expect(e.focused == [2])
        #expect(e.warps.isEmpty)
        #expect(r.wm.targetFrames == h.wm.targetFrames)
        #expect(r.wm.workspaceList() == h.wm.workspaceList())
        #expect(r.wm.windowList().map(\.id) == h.wm.windowList().map(\.id))
        #expect(r.info(11)?.tabs == [10])
        #expect(r.info(5)?.isSticky == true)
        #expect(r.info(6)?.isMinimised == true)
        #expect(r.width(1) == h.width(1))
        #expect(r.wm.snapshot() == h.wm.snapshot())
    }

    @Test func windowsAreMatchedByIDAndPid() {
        let h = busy()
        var r = Harness(snapshot: h.wm.snapshot())
        // After a reboot, window 8 belongs to another process: a different window.
        r.send(.syncWindows([facts(1), facts(8, pid: 4242)], focused: nil))
        #expect(r.columns(3).isEmpty)
        #expect(r.info(8)?.workspace == 1)
        #expect(r.columns(1) == [[1], [8]])
    }

    @Test func unmatchedWindowsGoThroughTheRules() {
        var config = WMConfig()
        config.rules = [WMRule(bundleID: "dev.zed.Zed", workspace: 2)]
        var h = Harness(config)
        h.open(1)
        var r = Harness(config, snapshot: h.wm.snapshot())
        r.send(.syncWindows([facts(1), facts(30, bundle: "dev.zed.Zed"), facts(31, resizable: false)], focused: nil))
        #expect(r.columns(2) == [[30]])
        #expect(r.floating(1) == [31])
        #expect(r.focused == 1) // found windows don't take focus
    }

    @Test func aRestoredTabGroupFollowsWhicheverTabIsSelectedNow() {
        let h = busy()
        var r = Harness(snapshot: h.wm.snapshot())
        r.send(.syncWindows([facts(10, pid: 7)], focused: nil))
        #expect(r.info(10)?.tabs == [11])
        #expect(r.columns(1) == [[10]])
    }

    @Test func aRestoredMinimisedWindowThatIsBackReturnsToTheStrip() {
        let h = busy()
        var r = Harness(snapshot: h.wm.snapshot())
        r.send(.syncWindows(liveWindows.map { var f = $0; f.isMinimised = false; return f }, focused: nil))
        #expect(r.info(6)?.isMinimised == false)
        #expect(r.columns(1).contains([6]))
    }

    @Test func withoutASavedLayoutStartupFocusesWhatMacOSHasFocused() {
        var h = Harness()
        let e = h.send(.syncWindows([facts(1), facts(2), facts(3)], focused: 2))
        #expect(h.columns() == [[1], [2], [3]])
        #expect(h.focused == 2)
        #expect(e.focused == [2])
        #expect(e.warps.isEmpty) // startup doesn't move the pointer
        // The hybrid rule still sized them as they arrived.
        #expect(h.width(0)?.spec == .fraction(0.5))
    }

    @Test func laterSyncsForgetVanishedWindowsAndAdoptNewOnesQuietly() {
        var h = Harness()
        h.send(.syncWindows([facts(1), facts(2)], focused: 2))
        let e = h.send(.syncWindows([facts(2), facts(3)], focused: 3))
        #expect(h.columns() == [[2], [3]])
        #expect(h.focused == 2)
        #expect(e.focused.isEmpty)
        #expect(!h.wm.knows(1))
    }

    @Test func rescueBringsEveryWindowOnScreen() {
        let h = busy()
        let frames = h.wm.rescueFrames()
        let ids = Set(frames.keys)
        #expect(ids == [1, 2, 3, 4, 5, 8, 11]) // not the minimised one
        for (id, r) in frames {
            #expect(laptop.visibleFrame.contains(r, tolerance: 0), "\(id): \(r)")
        }
        // Windows keep the size they have on their own workspace.
        #expect(frames[8] == col(0, 1680))
        #expect(frames[4] == rect(10, 20, 400, 300))
    }

    @Test func windowEventsBeforeTheFirstSyncWaitForIt() {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("focus left")
        var r = Harness(snapshot: h.wm.snapshot())
        // An AX observer firing during startup must not place windows or overwrite the file.
        #expect(r.send(.windowAppeared(facts(2))).isEmpty)
        #expect(r.send(.command(.workspace(3))).isEmpty)
        #expect(!r.wm.knows(2))
        r.send(.syncWindows([facts(1), facts(2)], focused: 2))
        #expect(r.columns() == [[1], [2]])
        #expect(r.focused == 1)
        #expect(r.wm.targetFrames == h.wm.targetFrames)
    }
}

@Suite struct QueryTests {
    @Test func windowAndWorkspaceListsDescribeTheLayout() throws {
        var h = Harness()
        h.open(1, bundle: "com.mitchellh.ghostty", title: "zsh")
        h.open(2, resizable: false, frame: rect(0, 0, 400, 300))
        h.cmd("workspace 2")
        h.open(3)
        let windows = h.wm.windowList()
        #expect(windows.map(\.id) == [1, 2, 3])
        let one = windows[0]
        #expect(one.bundleID == "com.mitchellh.ghostty" && one.title == "zsh")
        #expect(one.workspace == 1 && one.layout == .tiled && one.column == 0 && one.row == 0)
        #expect(one.frame == rect(1679, 1049, 1680, 1050))
        #expect(!one.isFocused)
        #expect(windows[1].layout == .floating && windows[1].column == nil)
        #expect(windows[2].isFocused)

        let spaces = h.wm.workspaceList()
        #expect(spaces.count == 9)
        #expect(spaces[0].columns == [[1]] && spaces[0].floating == [2] && spaces[0].windowCount == 2)
        #expect(spaces[0].focusedWindow == 2 && spaces[0].isPrevious)
        #expect(spaces[1].isCurrent && spaces[1].focusedWindow == 3)

        // Both encode for `--json`.
        let json = String(decoding: try JSONEncoder().encode(windows), as: UTF8.self)
        #expect(json.contains("\"layout\":\"floating\""))
        _ = try JSONEncoder().encode(spaces)
    }
}

@Suite struct HiddenRescueTests {
    @Test func aHiddenAppsParkedWindowIsBroughtBack() throws {
        var h = Harness()
        h.open(1)
        h.open(2)
        h.cmd("workspace 2")
        let parked = try #require(h.applied[2])
        #expect(!laptop.visibleFrame.contains(parked))
        h.readBack(1, h.applied[1]!)
        h.readBack(2, parked)
        h.send(.windowMinimised(2)) // ⌘H reports it the same way
        let r = try #require(h.wm.rescueFrames()[2])
        #expect(laptop.visibleFrame.contains(r, tolerance: 0))
        #expect(r.size == parked.size)
    }

    @Test func aWindowInTheDockThatWasOnScreenIsLeftAlone() {
        var h = Harness()
        h.open(1)
        h.readBack(1, h.applied[1]!)
        h.send(.windowMinimised(1))
        #expect(h.wm.rescueFrames().isEmpty)
    }
}
