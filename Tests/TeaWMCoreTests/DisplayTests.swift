import Foundation
import TeaWMCore
import Testing

// Multiple displays (roadmap step 5, design 4.6), on simulated arrangements. Every input goes
// through `Desk`, which checks after each one what must always hold with several displays:
// each display shows one workspace that's on it, the current one among them, no hidden
// window shows more than a sliver anywhere or lands on a second display, and no window of a
// shown workspace is drawn on a display other than its own.

private let uuidL = "11111111-1111-1111-1111-111111111111"
private let uuidE = "22222222-2222-2222-2222-222222222222"
private let uuidW = "33333333-3333-3333-3333-333333333333"

/// The laptop's panel, main, at the origin.
private let lap = Screen(id: 1, frame: rect(0, 0, 1680, 1050), uuid: uuidL, name: "Built-in Retina Display", isBuiltIn: true)
/// A 27-inch monitor to the right, top-aligned.
private let ext = Screen(id: 2, frame: rect(1680, 0, 2560, 1440), uuid: uuidE, name: "LG UltraFine")
/// The same monitor above the laptop, centred over it.
private let extAbove = Screen(id: 2, frame: rect(-440, -1440, 2560, 1440), uuid: uuidE, name: "LG UltraFine")
/// The same monitor alone, lid closed: now the main display, so at the origin.
private let extAlone = Screen(id: 2, frame: rect(0, 0, 2560, 1440), uuid: uuidE, name: "LG UltraFine")
/// A second monitor to the left of the laptop, a little taller.
private let west = Screen(id: 3, frame: rect(-1920, 0, 1920, 1080), uuid: uuidW, name: "Dell")
/// A 14-inch laptop at its default scale, and a 5K monitor scaled to 3008 points wide, lower.
private let small = Screen(id: 4, frame: rect(0, 0, 1512, 982), uuid: uuidL, name: "Built-in", isBuiltIn: true)
private let fiveK = Screen(id: 5, frame: rect(1512, -300, 3008, 1692), uuid: uuidE, name: "Studio Display")

private func pins(_ p: [Int: String]) -> WMConfig {
    var c = WMConfig()
    c.pins = p.mapValues { DisplayRef.parse($0)! }
    return c
}

/// The displays `r` covers any of.
private func touched(_ r: Rect, _ screens: [Screen]) -> [Screen] {
    screens.filter { Displays.overlap(r, $0.frame) > 0 }
}

/// How much of `r`'s width is on `s` (0 if they don't meet).
private func visibleWidth(_ r: Rect, on s: Screen) -> Double {
    Displays.overlap(r, s.frame) > 0 ? min(r.maxX, s.frame.maxX) - max(r.minX, s.frame.minX) : 0
}

/// A parking spot is off every display but for a sliver on one, and stays so when macOS
/// pushes a corner-parked window up by its title bar.
private func isSafelyParked(_ r: Rect, _ screens: [Screen], sliver: Double = 1) -> Bool {
    let t = touched(r, screens)
    guard t.count == 1, visibleWidth(r, on: t[0]) <= sliver else { return false }
    let pushed = Rect(x: r.x, y: r.y - Displays.parkingRise, width: r.width, height: r.height + Displays.parkingRise)
    let atBottom = r.minY >= t[0].frame.maxY - sliver - 0.5
    return !atBottom || touched(pushed, screens).map(\.id) == [t[0].id]
}

/// Whether a window of a shown workspace on `home` is drawn there and nowhere else: most of
/// it is on `home` (macOS draws it there only), or it's a parked sliver.
private func isDrawnOnlyOn(_ home: ScreenID, _ r: Rect, _ screens: [Screen]) -> Bool {
    if Displays.holder(of: r, in: screens)?.id == home { return true }
    return isSafelyParked(r, screens)
}

private func checkInvariants(_ wm: WMCore, sourceLocation: SourceLocation) {
    let displays = wm.displayList()
    let spaces = wm.workspaceList()
    for d in displays {
        #expect(d.workspace.map { d.workspaces.contains($0) } == true,
                "display \(d.id) shows \(String(describing: d.workspace)), not one of its \(d.workspaces)", sourceLocation: sourceLocation)
    }
    let shown = displays.compactMap(\.workspace)
    #expect(Set(shown).count == displays.count, "displays show \(shown)", sourceLocation: sourceLocation)
    #expect(displays.filter(\.isFocused).map(\.workspace) == [wm.currentWorkspace],
            "the focused display doesn't show the current workspace", sourceLocation: sourceLocation)
    #expect(spaces.filter(\.isVisible).map(\.number).sorted() == shown.sorted(), sourceLocation: sourceLocation)
    let ids = Set(wm.screens.map(\.id))
    #expect(spaces.allSatisfy { ids.contains($0.screen) }, "a workspace is on a display that's gone", sourceLocation: sourceLocation)
    for w in wm.windowList() {
        guard let r = w.frame, let n = w.workspace else { continue }
        if spaces[n - 1].isVisible {
            #expect(isDrawnOnlyOn(spaces[n - 1].screen, r, wm.screens),
                    "window \(w.id) of workspace \(n) at \(r) shows up off its display", sourceLocation: sourceLocation)
        } else {
            #expect(isSafelyParked(r, wm.screens), "window \(w.id), parked at \(r), shows", sourceLocation: sourceLocation)
        }
    }
}

/// A `Harness` with displays, checking the invariants after every input.
private struct Desk {
    var h: Harness

    init(_ screens: [Screen], _ config: WMConfig = WMConfig(), snapshot: WMSnapshot? = nil,
         sourceLocation: SourceLocation = #_sourceLocation) {
        h = Harness(config, screens: screens, snapshot: snapshot)
        checkInvariants(h.wm, sourceLocation: sourceLocation)
    }

    @discardableResult
    mutating func send(_ input: Input, sourceLocation: SourceLocation = #_sourceLocation) -> [Effect] {
        let e = h.send(input, sourceLocation: sourceLocation)
        checkInvariants(h.wm, sourceLocation: sourceLocation)
        return e
    }

    @discardableResult
    mutating func cmd(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) -> [Effect] {
        guard case .success(let c) = Command.parse(text) else {
            Issue.record("bad command \(text)", sourceLocation: sourceLocation)
            return []
        }
        return send(.command(c), sourceLocation: sourceLocation)
    }

    @discardableResult
    mutating func open(_ id: WindowID, resizable: Bool = true, title: String = "", frame: Rect = rect(100, 100, 800, 600),
                       sourceLocation: SourceLocation = #_sourceLocation) -> [Effect] {
        send(.windowAppeared(facts(id, title: title, resizable: resizable, frame: frame)), sourceLocation: sourceLocation)
    }

    @discardableResult
    mutating func plug(_ screens: [Screen], sourceLocation: SourceLocation = #_sourceLocation) -> [Effect] {
        send(.screensChanged(screens), sourceLocation: sourceLocation)
    }

    var wm: WMCore { h.wm }
    var current: Int { h.wm.currentWorkspace }
    var focused: WindowID? { h.wm.focusedWindow }
    /// The workspace each display shows, by display ID.
    var shows: [ScreenID: Int] {
        Dictionary(uniqueKeysWithValues: h.wm.displayList().compactMap { d in d.workspace.map { (d.id, $0) } })
    }
    var focusedDisplay: ScreenID? { h.wm.displayList().first(where: \.isFocused)?.id }
    func columns(_ n: Int) -> [[WindowID]] { h.wm.workspaceList()[n - 1].columns }
    func display(of n: Int) -> ScreenID { h.wm.workspaceList()[n - 1].screen }
    func frame(_ id: WindowID) -> Rect? { h.wm.targetFrames[id] }
    /// Everything a display change should put back as it was.
    var state: State { State(wm: h.wm) }

    struct State: Equatable {
        var targets: [WindowID: Rect]
        var displays: [DisplayInfo]
        var current: Int
        var focused: WindowID?
        var spaces: [WorkspaceInfo]

        init(wm: WMCore) {
            targets = wm.targetFrames
            displays = wm.displayList()
            current = wm.currentWorkspace
            focused = wm.focusedWindow
            spaces = wm.workspaceList()
        }
    }
}

private func warpsToDisplay(_ e: [Effect]) -> [ScreenID] {
    e.compactMap { if case .warpPointerToDisplay(let id, _, _) = $0 { id } else { nil } }
}

// MARK: - Placement and switching

@Suite struct DisplayPlacementTests {
    @Test func workspaceOneIsOnTheMainDisplayAndTheNextOnTheOther() {
        let d = Desk([lap, ext])
        #expect(d.shows == [1: 1, 2: 2])
        #expect(d.current == 1)
        let list = d.wm.displayList()
        #expect(list.map(\.id) == [1, 2]) // left to right
        #expect(list.map(\.isMain) == [true, false])
        #expect(list.map(\.isFocused) == [true, false])
        #expect(list.map(\.workspaces) == [[1, 3, 4, 5, 6, 7, 8, 9], [2]])
    }

    @Test func threeDisplaysTakeTheNextUnusedWorkspacesInOrder() {
        let d = Desk([lap, ext, west])
        #expect(d.shows == [1: 1, 2: 2, 3: 3])
        #expect(d.wm.displayList().map(\.id) == [3, 1, 2]) // west, laptop, east
    }

    @Test func pinsPlaceWorkspacesFromTheStart() {
        let d = Desk([lap, ext], pins([5: "external", 9: uuidE]))
        #expect(d.shows == [1: 1, 2: 5])
        #expect(d.wm.displayList().map(\.pinned) == [[], [5, 9]])
        #expect(d.display(of: 9) == 2)
    }

    @Test func workspaceOnePinnedElsewhereStartsThereWithFocus() {
        let d = Desk([lap, ext], pins([1: "external"]))
        #expect(d.shows == [1: 2, 2: 1])
        #expect(d.current == 1)
        #expect(d.focusedDisplay == 2)
    }

    @Test func aliasesNameTheRightDisplays() {
        let screens = [lap, ext, west]
        #expect(DisplayRef.parse("main")?.resolve(in: screens)?.id == 1)
        #expect(DisplayRef.parse("built-in")?.resolve(in: screens)?.id == 1)
        // The first display that isn't built in, left to right: the one on the left.
        #expect(DisplayRef.parse("external")?.resolve(in: screens)?.id == 3)
        #expect(DisplayRef.parse(uuidE.lowercased())?.resolve(in: screens)?.id == 2)
        #expect(DisplayRef.parse("External")?.resolve(in: [lap]) == nil)
        // A desktop Mac: "external" prefers the monitor that isn't main.
        let mainMonitor = Screen(id: 7, frame: rect(0, 0, 2560, 1440), uuid: uuidW)
        let second = Screen(id: 8, frame: rect(2560, 0, 1920, 1080), uuid: uuidE)
        #expect(DisplayRef.parse("external")?.resolve(in: [mainMonitor, second])?.id == 8)
        // With the monitor as the main display, it's still "external".
        let lapRight = Screen(id: 1, frame: rect(2560, 0, 1680, 1050), uuid: uuidL, isBuiltIn: true)
        #expect(DisplayRef.parse("external")?.resolve(in: [extAlone, lapRight])?.id == 2)
        #expect(DisplayRef.parse("left") == nil)
        #expect(DisplayRef.parse("1234") == nil)
    }

    @Test func switchingToAWorkspaceShownOnAnotherDisplayMovesFocusThere() {
        var d = Desk([lap, ext])
        d.open(1)
        let before = d.frame(1)
        let e = d.cmd("workspace 2")
        #expect(d.current == 2)
        #expect(d.shows == [1: 1, 2: 2]) // nothing moved
        #expect(e.setFrames.isEmpty)
        #expect(d.frame(1) == before) // still shown, not parked
        // 2 is empty: nothing to focus, and the pointer goes over there.
        #expect(e.clearsFocus)
        #expect(warpsToDisplay(e) == [2])
        let back = d.cmd("workspace 1")
        #expect(back.focused == [1])
        #expect(back.warps.map(\.0) == [1])
        #expect(warpsToDisplay(back).isEmpty)
    }

    @Test func aHiddenWorkspaceIsShownOnTheFocusedDisplay() {
        var c = WMConfig()
        c.followMovedWindow = false
        var d = Desk([lap, ext], c)
        d.open(1)
        d.open(2)
        d.cmd("move-to-workspace 3") // 2 to hidden 3, parked
        d.cmd("focus-display next") // to the external, showing 2
        let e = d.cmd("workspace 3")
        #expect(d.shows == [1: 1, 2: 3])
        #expect(d.current == 3)
        #expect(d.display(of: 3) == 2)
        // Laid out on the external, alone: the whole of it.
        #expect(e.frames[2] == ext.frame)
        #expect(e.focused == [2])
        // 2 stays on the external, hidden.
        #expect(d.display(of: 2) == 2)
    }

    @Test func aPinnedHiddenWorkspaceShowsOnItsOwnDisplay() {
        var d = Desk([lap, ext], pins([3: "external"]))
        #expect(d.shows == [1: 1, 2: 3])
        d.cmd("focus-display next")
        d.cmd("workspace 2") // the external shows 2; 3 is hidden there
        d.cmd("focus-display prev")
        let e = d.cmd("workspace 3")
        #expect(d.shows == [1: 1, 2: 3])
        #expect(d.current == 3)
        #expect(warpsToDisplay(e) == [2])
    }

    @Test func movingAWindowToAWorkspaceShownElsewhereLaysItOutThere() {
        var c = WMConfig()
        c.followMovedWindow = false
        var d = Desk([lap, ext], c)
        d.open(1)
        d.open(2)
        let e = d.cmd("move-to-workspace 2")
        #expect(d.current == 1)
        #expect(e.frames[2] == ext.frame)
        #expect(e.frames[1] == col(0, 1680))
    }

    @Test func nextAndPreviousStayOnTheFocusedDisplay() {
        var c = pins([3: "external"])
        c.followMovedWindow = false
        var d = Desk([lap, ext], c)
        d.open(1)
        for n: WindowID in 2 ... 4 {
            d.open(n)
            d.cmd("move-to-workspace \(n)")
        }
        d.cmd("focus-display next")
        d.cmd("workspace 2") // the external shows 2 now; 3 is pinned there
        d.cmd("focus-display prev")
        #expect(d.shows == [1: 1, 2: 2])
        let e = d.cmd("workspace-next")
        #expect(d.current == 4)
        #expect(d.shows == [1: 4, 2: 2])
        #expect(e.focused == [4])
        let stop = d.cmd("workspace-next")
        #expect(stop.visible.isEmpty)
        d.cmd("workspace-prev")
        #expect(d.current == 1)
    }
}

// MARK: - Display commands

@Suite struct DisplayCommandTests {
    @Test func focusDisplayGoesLeftToRightAndWraps() {
        var d = Desk([lap, ext, west])
        var seen: [ScreenID] = []
        for _ in 0 ..< 3 {
            d.cmd("focus-display next")
            seen += d.focusedDisplay.map { [$0] } ?? []
        }
        #expect(seen == [2, 3, 1]) // from the laptop: east, round to west, back
        d.cmd("focus-display prev")
        #expect(d.focusedDisplay == 3)
    }

    @Test func moveToDisplaySendsTheWindowAndFollows() {
        var d = Desk([lap, ext])
        d.open(1)
        d.open(2)
        let e = d.cmd("move-to-display next")
        #expect(d.current == 2)
        #expect(d.columns(2) == [[2]])
        #expect(d.focused == 2)
        #expect(e.frames[2] == ext.frame)
        #expect(e.frames[1] == col(0, 1680)) // alone again on the laptop: full width
        #expect(e.focused == [2])
        #expect(e.warps.map(\.0) == [2])
    }

    @Test func moveToDisplayCarriesAFloatingWindow() {
        var d = Desk([lap, ext])
        d.open(1)
        d.open(2, resizable: false, frame: rect(0, 0, 400, 300)) // floats, centred on the laptop
        #expect(d.frame(2) == rect(640, 375, 400, 300))
        let e = d.cmd("move-to-display next")
        // The same place relative to the display: centred on the external.
        #expect(e.frames[2] == rect(2760, 570, 400, 300))
        #expect(d.wm.window(2)?.workspace == 2)
    }

    @Test func moveWorkspaceToDisplayTakesItAndYouAlong() {
        var d = Desk([lap, ext])
        d.open(1)
        d.open(2)
        let e = d.cmd("move-workspace-to-display next")
        #expect(d.current == 1)
        #expect(d.display(of: 1) == 2)
        #expect(d.shows == [1: 3, 2: 1]) // the laptop shows the next free workspace
        #expect(e.frames[1] == rect(1680, 0, 1280, 1440))
        #expect(e.frames[2] == rect(2960, 0, 1280, 1440))
        // Focus stayed on 2, which moved: the pointer follows it.
        #expect(e.warps.map(\.0) == [2])
        #expect(d.display(of: 2) == 2) // 2 stays on the external, hidden
    }

    @Test func aPinnedWorkspaceStaysWhereItIsPinned() {
        var d = Desk([lap, ext], pins([1: "main"]))
        d.open(1)
        let e = d.cmd("move-workspace-to-display next")
        #expect(e.visible.isEmpty)
        #expect(d.display(of: 1) == 1)
    }

    @Test func displayCommandsDoNothingWithOneDisplay() {
        var h = Harness()
        h.open(1)
        h.open(2)
        for text in ["focus-display next", "focus-display prev", "move-to-display next", "move-workspace-to-display prev"] {
            let e = h.cmd(text)
            #expect(e.visible.isEmpty, "\(text)")
        }
        #expect(h.columns() == [[1], [2]])
    }
}

@Suite struct DisplayDragTests {
    /// 1 and 2 side by side on the laptop (workspace 1); 3 on the external (workspace 2).
    private func twoDisplays() -> Desk {
        var d = Desk([lap, ext])
        d.open(1)
        d.open(2)
        d.cmd("focus-display next")
        d.open(3)
        d.cmd("focus-display prev")
        return d
    }

    @Test func aTiledWindowDroppedOnAnotherDisplayJoinsThatDisplaysWorkspace() {
        var d = twoDisplays()
        #expect(d.current == 1)
        #expect(d.focused == 2)
        #expect(d.columns(1) == [[1], [2]])
        let e = d.send(.frameReported(2, rect(2000, 100, 800, 600), requested: nil))
        #expect(d.current == 2) // followed the window to the external
        #expect(d.shows == [1: 1, 2: 2])
        #expect(d.columns(1) == [[1]])
        #expect(d.columns(2) == [[3], [2]])
        #expect(d.wm.window(2)?.workspace == 2)
        #expect(d.wm.window(2)?.layout == .tiled)
        #expect(d.focused == 2)
        #expect(e.frames[1] == col(0, 1680))
        #expect(e.frames[2] == rect(2960, 0, 1280, 1440))
        #expect(e.frames[3] == rect(1680, 0, 1280, 1440))
    }

    @Test func aWindowDroppedMostlyOnItsOwnDisplaySnapsBack() {
        var d = twoDisplays()
        let before = d.frame(2)!
        let e = d.send(.frameReported(2, rect(1200, 100, 800, 600), requested: nil))
        #expect(d.current == 1)
        #expect(d.columns(1) == [[1], [2]])
        #expect(d.columns(2) == [[3]])
        #expect(e.frames[2] == before)
    }

    @Test func aWindowDroppedOnTheCurrentDisplayFromAnotherDisplayIsFocused() {
        var d = twoDisplays() // focused on workspace 1, the laptop's
        let e = d.send(.frameReported(3, rect(200, 100, 800, 600), requested: nil))
        #expect(d.current == 1)
        #expect(d.shows == [1: 1, 2: 2])
        #expect(d.columns(1) == [[1], [2], [3]])
        #expect(d.columns(2).isEmpty)
        #expect(d.focused == 3)
        #expect(e.focused == [3])
        #expect(e.warps.isEmpty)
    }

    @Test func aTiledWindowDroppedOnAnotherDisplayWithoutFollowingLeavesFocus() {
        var c = WMConfig()
        c.followMovedWindow = false
        var d = Desk([lap, ext], c)
        d.open(1)
        d.open(2)
        d.cmd("focus-display next")
        d.open(3)
        d.cmd("focus-display prev")
        let e = d.send(.frameReported(2, rect(2000, 100, 800, 600), requested: nil))
        #expect(d.current == 1)
        #expect(d.shows == [1: 1, 2: 2])
        #expect(d.columns(1) == [[1]])
        #expect(d.columns(2) == [[3], [2]])
        #expect(d.focused == 1)
        #expect(e.focused == [1])
    }
}

// MARK: - Pointer

@Suite struct DisplayPointerTests {
    /// 1 on the laptop and 2 on the external, focus on 1.
    private func twoDisplays() -> Desk {
        var d = Desk([lap, ext])
        d.open(1)
        d.cmd("workspace 2")
        d.open(2)
        d.cmd("workspace 1")
        return d
    }

    @Test func theHitTestLooksAtTheDisplayUnderThePointer() {
        let d = twoDisplays()
        #expect(d.wm.hitTest(Point(x: 2000, y: 500))?.window == 2)
        #expect(d.wm.hitTest(Point(x: 500, y: 500))?.window == 1)
        #expect(d.wm.hitTest(Point(x: 2000, y: 1300))?.window == 2)
        #expect(d.wm.hitTest(Point(x: 500, y: 1300)) == nil) // below the laptop: no display
    }

    @Test func hoverOnAnotherDisplayFocusesThere() {
        var d = twoDisplays()
        d.send(.pointerMoved(Point(x: 2000, y: 500)))
        let e = d.send(.tick)
        #expect(d.current == 2)
        #expect(d.focused == 2)
        #expect(e.focused == [2])
        #expect(e.warps.isEmpty)
        #expect(e.setFrames.isEmpty)
        #expect(d.shows == [1: 1, 2: 2])
    }

    @Test func aClickOnAnotherDisplayFocusesThereWithoutAFocusRequest() {
        var d = twoDisplays()
        let e = d.send(.pointerClicked(Point(x: 3000, y: 900)))
        #expect(d.current == 2)
        #expect(e.focused.isEmpty) // the click already did it
        #expect(e.warps.isEmpty)
    }

    @Test func externalFocusOnAnotherDisplayLeavesBothShown() {
        var d = twoDisplays()
        let e = d.send(.focusChanged(2))
        #expect(d.current == 2)
        #expect(e.setFrames.isEmpty)
        #expect(d.shows == [1: 1, 2: 2])
    }
}

// MARK: - Parking (pure)

@Suite struct ParkingTests {
    private let sizes = [Size(width: 800, height: 600), Size(width: 1680, height: 1050), Size(width: 2560, height: 1440),
                         Size(width: 400, height: 1300)]

    private func spot(_ size: Size, _ home: Screen, _ screens: [Screen]) -> Rect {
        Displays.parkingSpot(size, home: home, screens: screens, sliver: 1)
    }

    @Test func oneDisplayParksInTheBottomRightCornerAsBefore() {
        #expect(spot(Size(width: 800, height: 600), laptop, [laptop]) == rect(1679, 1049, 800, 600))
        #expect(spot(Size(width: 800, height: 600), lap, [lap]) == rect(1679, 1049, 800, 600))
    }

    @Test func sideBySideEachParksOnTheSideWithNoNeighbour() {
        let screens = [lap, ext]
        // The laptop's right has the external: its bottom-left corner.
        #expect(spot(Size(width: 800, height: 600), lap, screens) == rect(-799, 1049, 800, 600))
        // The external's right is free.
        #expect(spot(Size(width: 800, height: 600), ext, screens) == rect(4239, 1439, 800, 600))
    }

    @Test func aMonitorAboveLeavesTheLaptopsCornersFree() {
        let screens = [lap, extAbove]
        #expect(spot(Size(width: 800, height: 600), lap, screens) == rect(1679, 1049, 800, 600))
        // The monitor overhangs the laptop on the right: its bottom-right corner is clear.
        #expect(spot(Size(width: 800, height: 600), extAbove, screens) == rect(2119, -1, 800, 600))
    }

    @Test func aNarrowMonitorRightAboveFallsBackToItsSidesThenTheLaptop() {
        let narrow = Screen(id: 6, frame: rect(200, -900, 1280, 900), uuid: uuidE)
        let screens = [lap, narrow]
        // Both bottom corners would hang down over the laptop; a short window fits on a side.
        #expect(spot(Size(width: 800, height: 600), narrow, screens) == rect(1479, -900, 800, 600))
        // A tall one fits nowhere on it: the laptop's corner.
        #expect(spot(Size(width: 800, height: 1000), narrow, screens) == rect(1679, 1049, 800, 1000))
    }

    @Test func theMiddleOfThreeParksOnAnOuterDisplay() {
        let screens = [lap, ext, west]
        let r = spot(Size(width: 800, height: 600), lap, screens)
        #expect(isSafelyParked(r, screens))
        #expect(touched(r, screens).map(\.id) == [2])
    }

    @Test func everyArrangementParksSafely() {
        let westOfLaptop = Screen(id: 9, frame: rect(-2560, 0, 2560, 1440), uuid: uuidW)
        let lapRightLower = Screen(id: 1, frame: rect(2560, 390, 1680, 1050), uuid: uuidL, isBuiltIn: true)
        let arrangements: [[Screen]] = [
            [lap, ext], [lap, westOfLaptop], [lap, extAbove], [lap, west], [lap, ext, west],
            [small, fiveK], [extAlone, lapRightLower],
        ]
        for screens in arrangements {
            for home in screens {
                for size in sizes {
                    let r = spot(size, home, screens)
                    #expect(isSafelyParked(r, screens), "\(size) from \(home.id) in \(screens.map(\.frame)): \(r)")
                }
            }
        }
    }
}

// MARK: - Strips next to a neighbour

@Suite struct DisplayStripTests {
    @Test func anOffScreenColumnSliversOnTheEdgeWithNoNeighbour() {
        var d = Desk([lap, ext])
        for id: WindowID in 1 ... 3 { d.open(id) } // view [2][3]: 1 is off to the left
        #expect(d.frame(1) == col(-839, 840)) // the laptop's left is free, as on one display
        d.cmd("focus left")
        d.cmd("focus left") // view [1][2]: 3 is off to the right, where the external is
        #expect(d.frame(3) == col(-839, 840)) // so it waits on the left edge instead
        #expect(d.frame(1) == col(0, 840))
    }

    @Test func anOffScreenColumnOnTheRightMonitorSliversOnItsRightEdge() {
        var d = Desk([lap, ext])
        d.cmd("focus-display next")
        for id: WindowID in 1 ... 3 { d.open(id) } // view [2][3]: 1 is off to the left, the laptop's side
        #expect(d.frame(1) == rect(4239, 0, 1280, 1440))
    }

    @Test func aMostlyHiddenColumnNextToANeighbourBecomesASliver() {
        var c = WMConfig()
        c.newColumnWidth = .fraction(0.45)
        var d = Desk([lap, ext], c)
        for id: WindowID in 1 ... 3 { d.open(id) } // 756 each
        d.cmd("focus left")
        d.cmd("focus left")
        #expect(d.frame(1) == rect(0, 0, 756, 1050))
        #expect(d.frame(2) == rect(756, 0, 756, 1050))
        // 168 on the laptop and 588 over the external, so macOS would draw it there: a
        // sliver on the free side instead.
        #expect(d.frame(3) == rect(-755, 0, 756, 1050))
    }

    @Test func aMostlyVisibleColumnNextToANeighbourStaysPartlyVisible() {
        var d = Desk([lap, ext])
        d.open(1)
        d.open(2)
        d.cmd("cycle-width") // ⅔: 1120
        d.cmd("focus left")
        // 840 on the laptop, 280 over the external: drawn on the laptop, cut off at its edge.
        #expect(d.frame(2) == rect(840, 0, 1120, 1050))
    }
}

// MARK: - Unplugging and plugging back in

@Suite struct DisplayPlugTests {
    /// 1: two columns on the laptop; 2: three columns on the external, one of them yours at
    /// ⅔, and a floating window; focus on the external.
    private func working() -> Desk {
        var d = Desk([lap, ext])
        d.open(1)
        d.open(2)
        d.cmd("focus-display next")
        d.open(3)
        d.open(4)
        d.open(5)
        d.open(6, resizable: false, frame: rect(0, 0, 600, 400))
        d.cmd("focus left") // from the floating window back to 5
        d.cmd("cycle-width")
        return d
    }

    @Test func unplugMovesWorkspacesToTheMainDisplayKeepingColumnsAndFocus() {
        var d = working()
        let widths = (0 ..< 3).map { d.wm.columnWidth(workspace: 2, column: $0) }
        let e = d.plug([lap])
        #expect(d.display(of: 2) == 1)
        #expect(d.current == 2) // where you were working stays in front
        #expect(d.focused == 5)
        #expect(d.shows == [1: 2])
        #expect(d.columns(2) == [[3], [4], [5]])
        #expect((0 ..< 3).map { d.wm.columnWidth(workspace: 2, column: $0) } == widths)
        #expect(d.columns(1) == [[1], [2]]) // hidden now, parked
        #expect(e.setFrames.count == 6)
        // The same columns in view, and the floating window on the laptop, centred as it was.
        #expect(d.frame(5) == rect(560, 0, 1120, 1050))
        #expect(d.frame(6) == rect(540, 325, 600, 400))
    }

    @Test func replugReturnsEveryWorkspace() {
        var d = working()
        let before = d.state
        d.plug([lap])
        d.plug([lap, ext])
        #expect(d.state == before)
    }

    @Test func aBurstWithTheSettlingRepeatStillReturnsEverything() {
        var d = working()
        let before = d.state
        d.plug([lap])
        let once = d.state
        d.plug([lap]) // the 2 s settling pass
        #expect(d.state == once)
        d.plug([lap, ext])
        d.plug([lap, ext])
        #expect(d.state == before)
    }

    @Test func switchingWhileUnpluggedStillReturnsThemOnReplug() {
        var d = working()
        d.plug([lap])
        d.cmd("workspace 1")
        d.cmd("workspace 2")
        d.cmd("workspace 1")
        d.plug([lap, ext])
        #expect(d.display(of: 2) == 2)
        #expect(d.shows == [1: 1, 2: 2])
        #expect(d.current == 1)
    }

    /// The returning workspace is the current one: it goes back, and focus goes with it.
    @Test func replugWhileTheReturningWorkspaceIsCurrentKeepsFocusOnIt() {
        var d = working()
        d.plug([lap])
        #expect(d.current == 2)
        let e = d.plug([lap, ext])
        #expect(d.current == 2)
        #expect(d.shows == [1: 1, 2: 2])
        #expect(d.focused == 5)
        #expect(d.focusedDisplay == 2)
        #expect(e.focused.isEmpty) // the same window keeps focus
    }

    @Test func closingTheLidMovesTheOriginAndOpeningItPutsEverythingBack() {
        var d = working()
        let before = d.state
        let floatBefore = d.frame(6)
        d.plug([extAlone]) // lid closed: the monitor is main, at the origin
        #expect(d.shows == [2: 2])
        #expect(d.display(of: 1) == 2)
        // The floating window stays where it was on the monitor, which has moved by 1680.
        #expect(d.frame(6) == floatBefore.map { rect($0.x - 1680, $0.y, $0.width, $0.height) })
        d.plug([lap, ext])
        #expect(d.state == before)
    }

    @Test func chainedUnplugsReturnInTurn() {
        var d = Desk([lap, ext, west])
        d.open(1)
        d.cmd("focus-display next")
        d.open(2)
        d.cmd("focus-display next")
        d.open(3)
        let before = d.state
        d.plug([lap, ext]) // the west monitor goes
        #expect(d.display(of: 3) == 1)
        d.plug([lap]) // then the east
        #expect(Set(d.wm.workspaceList().map(\.screen)) == [1])
        d.plug([lap, ext])
        #expect(d.display(of: 2) == 2)
        #expect(d.display(of: 3) == 1) // its display is still away
        d.plug([lap, ext, west])
        #expect(d.state == before)
    }

    @Test func aPinnedWorkspaceWaitsOnTheMainDisplayForItsDisplay() {
        var d = Desk([lap], pins([3: uuidE]))
        d.cmd("workspace 3")
        d.open(1)
        #expect(d.display(of: 3) == 1)
        d.cmd("workspace 1")
        d.plug([lap, ext])
        #expect(d.display(of: 3) == 2)
        #expect(d.shows == [1: 1, 2: 3])
        #expect(d.frame(1) == ext.frame)
    }

    @Test func theSameDisplaysAgainChangeNothing() {
        var d = working()
        let before = d.state
        let e = d.plug([lap, ext])
        #expect(d.state == before)
        #expect(e.frames == before.targets) // every frame re-sent, none changed
    }

    @Test func aNewNameOrUUIDForTheSameGeometryMovesNoWindow() {
        var d = Desk([lap])
        for id: WindowID in 1 ... 3 { d.open(id) }
        d.cmd("centre")
        let before = d.wm.targetFrames
        let renamed = Screen(id: 1, frame: lap.frame, uuid: uuidW, name: "Built-in (renamed)", isBuiltIn: true)
        let e = d.plug([renamed])
        #expect(e.frames == before)
        #expect(d.wm.viewOffset(workspace: 1) == 1260)
    }

    @Test func aWorkspaceMovedToABiggerDisplayKeepsTheSameColumnsInView() {
        var d = Desk([small, fiveK])
        for id: WindowID in 1 ... 3 { d.open(id) } // ½ of 1512: 756; view [2][3]
        #expect(d.wm.viewOffset(workspace: 1) == 756)
        d.cmd("move-workspace-to-display next")
        #expect(d.wm.viewOffset(workspace: 1) == 1504)
        #expect(d.frame(2) == rect(1512, -300, 1504, 1692))
        #expect(d.frame(3) == rect(3016, -300, 1504, 1692))
    }

    @Test func aMonitorPluggedInLaterTakesAnEmptyWorkspace() {
        var d = Desk([lap])
        d.open(1)
        d.cmd("workspace 2")
        d.open(2)
        d.cmd("workspace 3")
        d.open(3)
        d.cmd("workspace 1")
        d.plug([lap, ext])
        #expect(d.shows == [1: 1, 2: 4]) // not 2, which has a window: nothing moves
        #expect(d.display(of: 2) == 1)
        #expect(d.display(of: 3) == 1)
    }

    /// The monitor above the laptop: three columns and a hidden workspace on each, then the
    /// monitor unplugged and back, and the lid closed and opened.
    @Test func stackedDisplaysKeepEveryWindowOffTheOtherAndComeBack() {
        var d = Desk([lap, extAbove])
        for id: WindowID in 1 ... 3 { d.open(id) }
        d.cmd("workspace 3")
        d.open(7)
        d.cmd("workspace 1") // 3 hidden on the laptop
        d.cmd("focus-display next")
        for id: WindowID in 4 ... 6 { d.open(id) }
        d.cmd("workspace 4")
        d.open(8)
        d.cmd("workspace 2") // 4 hidden on the monitor
        #expect(d.shows == [1: 1, 2: 2])
        // The laptop's off-screen column waits at its right edge, below the monitor's reach;
        // the monitor's, at its own left edge, above the laptop.
        #expect(d.frame(1) == col(-839, 840))
        #expect(d.frame(4) == rect(-1719, -1440, 1280, 1440))
        let before = d.state
        d.plug([lap])
        #expect(d.current == 2)
        d.plug([lap, extAbove])
        #expect(d.state == before)
        d.plug([extAlone]) // the lid closed
        #expect(d.shows == [2: 2])
        d.plug([lap, extAbove])
        #expect(d.state == before)
    }

    @Test func aMinimisedFloatingWindowComesBackOnItsWorkspacesNewDisplay() {
        var d = working()
        d.send(.windowMinimised(6))
        d.plug([lap])
        d.send(.windowRestored(6))
        #expect(d.frame(6) == rect(540, 325, 600, 400))
    }

    @Test func stickyWindowsStayOnTheirDisplay() {
        var d = Desk([lap, ext])
        d.open(1)
        d.open(9, title: "Picture in Picture", frame: rect(3800, 1100, 400, 225)) // on the external
        d.cmd("workspace 3")
        #expect(d.frame(9) == rect(3800, 1100, 400, 225))
        d.plug([lap])
        // Its display went: onto the laptop, near the same corner.
        #expect(d.frame(9) == rect(1280, 772, 400, 225))
    }
}

// MARK: - Startup, persistence and config

@Suite struct DisplayPersistenceTests {
    @Test func aOneDisplayLayoutFileHasNoDisplayKeys() throws {
        var h = Harness()
        h.open(1)
        h.cmd("workspace 2")
        let json = String(decoding: try JSONEncoder().encode(h.wm.snapshot()), as: UTF8.self)
        #expect(!json.contains("\"display\""))
        #expect(!json.contains("\"shown\""))
        #expect(!json.contains("\"returnTo\""))
    }

    @Test func aRestartBringsBackEachDisplaysWorkspace() throws {
        var d = Desk([lap, ext])
        d.open(1)
        d.cmd("focus-display next")
        d.cmd("workspace 4")
        d.open(2)
        let snap = try JSONDecoder().decode(WMSnapshot.self, from: try JSONEncoder().encode(d.wm.snapshot()))
        var r = Desk([lap, ext], snapshot: snap)
        r.send(.syncWindows([facts(1), facts(2)], focused: nil))
        #expect(r.shows == [1: 1, 2: 4])
        #expect(r.current == 4)
        #expect(r.frame(2) == ext.frame)
    }

    @Test func aRestartWithoutTheMonitorIsAnUnplugAndItStillComesBack() {
        var d = Desk([lap, ext])
        d.open(1)
        d.cmd("focus-display next")
        d.open(2)
        d.cmd("focus-display next")
        var r = Desk([lap], snapshot: d.wm.snapshot())
        r.send(.syncWindows([facts(1), facts(2)], focused: nil))
        #expect(r.display(of: 2) == 1)
        #expect(r.shows == [1: 1])
        // The memory goes through another save and restart too.
        var s = Desk([lap], snapshot: r.wm.snapshot())
        s.send(.syncWindows([facts(1), facts(2)], focused: nil))
        s.plug([lap, ext])
        #expect(s.display(of: 2) == 2)
        #expect(s.shows == [1: 1, 2: 2])
    }

    /// Restarted while unplugged, and the monitor plugged back in: it shows what it showed
    /// before, not the guess made before the restore, and the laptop keeps its own.
    @Test func aRestartWhileUnpluggedShowsWhatTheMonitorShowedOnReplug() {
        var d = Desk([lap, ext])
        d.open(1)
        d.cmd("workspace 2") // on the monitor
        d.open(2)
        d.cmd("workspace 4") // hidden: shown on the monitor in place of 2
        d.open(4)
        d.cmd("focus-display prev")
        d.cmd("workspace 3") // hidden: shown on the laptop
        d.open(3)
        d.cmd("workspace 1")
        d.plug([lap])
        var r = Desk([lap, ext], snapshot: d.wm.snapshot())
        r.send(.syncWindows([facts(1), facts(2), facts(3), facts(4)], focused: nil))
        #expect(r.shows == [1: 1, 2: 4])
        #expect(r.display(of: 2) == 2)
        #expect(r.display(of: 3) == 1)
    }

    @Test func aSyncPutsWindowsOnTheWorkspaceOfTheirDisplay() {
        var d = Desk([lap, ext])
        d.send(.syncWindows([facts(1, frame: rect(100, 100, 800, 600)), facts(2, frame: rect(2000, 200, 800, 600))], focused: 1))
        #expect(d.columns(1) == [[1]])
        #expect(d.columns(2) == [[2]])
        // A new window still joins the focused display's workspace.
        d.open(3, frame: rect(2200, 300, 800, 600))
        #expect(d.columns(1) == [[1], [3]])
    }

    @Test func changedPinsMoveWorkspacesOnReload() {
        var d = Desk([lap, ext])
        d.cmd("workspace 3") // shown on the laptop
        d.open(1)
        d.send(.configChanged(pins([3: "external"])))
        #expect(d.display(of: 3) == 2)
        #expect(d.current == 3) // focus goes with it
        #expect(d.shows == [1: 1, 2: 3])
        #expect(d.frame(1) == ext.frame)
    }

    @Test func everyWorkspacePinnedElsewhereStillLeavesTheDisplayOneToShow() {
        let d = Desk([lap, ext], pins(Dictionary(uniqueKeysWithValues: (1 ... 9).map { ($0, "main") })))
        #expect(d.shows == [1: 1, 2: 2])
    }

    /// Pins on one display change nothing at all: the same inputs, the same effects.
    @Test func pinsAreInertOnOneDisplay() {
        var plain = Harness()
        var pinned = Harness(pins([2: "external", 3: "main", 4: uuidE, 5: "built-in"]))
        let script: [Input] = [
            .windowAppeared(facts(1)), .windowAppeared(facts(2)), .command(.workspace(3)), .windowAppeared(facts(3)),
            .command(.workspaceNext), .command(.workspacePrev), .command(.workspace(4)), .command(.moveToWorkspace(2)),
            .command(.workspacePrevious), .command(.focusDisplay(.next)), .command(.moveWorkspaceToDisplay(.next)),
            .configChanged(pins([7: "main"])), .screensChanged([laptop]), .pointerMoved(Point(x: 300, y: 300)), .tick,
        ]
        for input in script {
            let a = plain.send(input)
            let b = pinned.send(input)
            #expect(a == b, "\(input)")
        }
        #expect(plain.wm.snapshot() == pinned.wm.snapshot())
    }
}
