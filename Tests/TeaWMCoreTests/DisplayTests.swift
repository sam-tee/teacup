import Foundation
import TeaWMCore
import Testing

// Multiple displays (roadmap step 5, design 4.6), on simulated arrangements. Every input goes
// through `Desk`, which checks after each one what must always hold with several displays:
// workspaces 1–9 are on the main display and each other display has one of its own, from 10;
// each display shows one workspace that's on it, the current one among them; no hidden window
// shows more than a sliver anywhere or lands on a second display; and no window of a shown
// workspace is drawn on a display other than its own.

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
    let byNumber = Dictionary(uniqueKeysWithValues: spaces.map { ($0.number, $0) })
    for d in displays {
        #expect(d.workspace.map { d.workspaces.contains($0) } == true,
                "display \(d.id) shows \(String(describing: d.workspace)), not one of its \(d.workspaces)", sourceLocation: sourceLocation)
        if d.isMain {
            #expect(Array(d.workspaces.prefix(9)) == Array(1 ... 9),
                    "the main display has \(d.workspaces), not 1–9 first", sourceLocation: sourceLocation)
            #expect(d.workspaces.dropFirst(9).allSatisfy { $0 >= 10 }, sourceLocation: sourceLocation)
        } else {
            #expect(d.workspaces.count == 1 && d.workspaces[0] >= 10,
                    "display \(d.id) has \(d.workspaces), not one of its own", sourceLocation: sourceLocation)
        }
    }
    #expect(spaces.map(\.number) == spaces.map(\.number).sorted(), sourceLocation: sourceLocation)
    let shown = displays.compactMap(\.workspace)
    #expect(Set(shown).count == displays.count, "displays show \(shown)", sourceLocation: sourceLocation)
    #expect(displays.filter(\.isFocused).map(\.workspace) == [wm.currentWorkspace],
            "the focused display doesn't show the current workspace", sourceLocation: sourceLocation)
    #expect(spaces.filter(\.isVisible).map(\.number).sorted() == shown.sorted(), sourceLocation: sourceLocation)
    let ids = Set(wm.screens.map(\.id))
    #expect(spaces.allSatisfy { ids.contains($0.screen) }, "a workspace is on a display that's gone", sourceLocation: sourceLocation)
    for w in wm.windowList() {
        guard let r = w.frame, let n = w.workspace, let space = byNumber[n] else { continue }
        if space.isVisible {
            #expect(isDrawnOnlyOn(space.screen, r, wm.screens),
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
    /// Every workspace there is, by number.
    var numbers: [Int] { h.wm.workspaceList().map(\.number) }
    private func space(_ n: Int) -> WorkspaceInfo? { h.wm.workspaceList().first { $0.number == n } }
    func columns(_ n: Int) -> [[WindowID]] { space(n)?.columns ?? [] }
    func display(of n: Int) -> ScreenID? { space(n)?.screen }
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
    @Test func theMainDisplayHasOneToNineAndTheOtherOneOfItsOwn() {
        let d = Desk([lap, ext])
        #expect(d.shows == [1: 1, 2: 10])
        #expect(d.current == 1)
        let list = d.wm.displayList()
        #expect(list.map(\.id) == [1, 2]) // left to right
        #expect(list.map(\.isMain) == [true, false])
        #expect(list.map(\.isFocused) == [true, false])
        #expect(list.map(\.workspaces) == [Array(1 ... 9), [10]])
        #expect(d.numbers == Array(1 ... 10))
    }

    @Test func eachExtraDisplayGetsTheNextNumberInTheOrderListed() {
        let d = Desk([lap, ext, west])
        #expect(d.shows == [1: 1, 2: 10, 3: 11])
        #expect(d.wm.displayList().map(\.id) == [3, 1, 2]) // west, laptop, east
    }

    @Test func switchingToTheOtherDisplaysWorkspaceMovesFocusThere() {
        var d = Desk([lap, ext])
        d.open(1)
        let before = d.frame(1)
        let e = d.cmd("workspace 10")
        #expect(d.current == 10)
        #expect(d.shows == [1: 1, 2: 10]) // nothing moved
        #expect(e.setFrames.isEmpty)
        #expect(d.frame(1) == before) // still shown, not parked
        // 10 is empty: nothing to focus, and the pointer goes over there.
        #expect(e.clearsFocus)
        #expect(warpsToDisplay(e) == [2])
        let back = d.cmd("workspace 1")
        #expect(back.focused == [1])
        #expect(back.warps.map(\.0) == [1])
        #expect(warpsToDisplay(back).isEmpty)
    }

    @Test func aHiddenWorkspaceAlwaysShowsOnTheMainDisplay() {
        var c = WMConfig()
        c.followMovedWindow = false
        var d = Desk([lap, ext], c)
        d.open(1)
        d.open(2)
        d.cmd("move-to-workspace 3") // 2 to hidden 3, parked
        d.cmd("focus-display next") // to the external, showing 10
        let e = d.cmd("workspace 3")
        #expect(d.shows == [1: 3, 2: 10])
        #expect(d.current == 3)
        #expect(d.focusedDisplay == 1)
        #expect(d.display(of: 3) == 1)
        // Laid out on the laptop, alone: the whole of it.
        #expect(e.frames[2] == col(0, 1680))
        #expect(e.focused == [2])
        #expect(e.warps.map(\.0) == [2])
    }

    @Test func anEmptyMainWorkspaceFromTheOtherDisplayTakesThePointerToTheMainDisplay() {
        var d = Desk([lap, ext])
        d.cmd("focus-display next")
        let e = d.cmd("workspace 3")
        #expect(d.current == 3)
        #expect(d.shows == [1: 3, 2: 10])
        #expect(warpsToDisplay(e) == [1])
    }

    @Test func movingAWindowToTheOtherDisplaysWorkspaceLaysItOutThere() {
        var c = WMConfig()
        c.followMovedWindow = false
        var d = Desk([lap, ext], c)
        d.open(1)
        d.open(2)
        let e = d.cmd("move-to-workspace 10")
        #expect(d.current == 1)
        #expect(e.frames[2] == ext.frame)
        #expect(e.frames[1] == col(0, 1680))
    }

    @Test func movingAWindowFromTheOtherDisplayToANumberSendsItToTheMainDisplay() {
        var d = Desk([lap, ext])
        d.cmd("focus-display next")
        d.open(1)
        let e = d.cmd("move-to-workspace 2")
        #expect(d.current == 2)
        #expect(d.shows == [1: 2, 2: 10])
        #expect(d.columns(2) == [[1]])
        #expect(d.columns(10).isEmpty)
        #expect(e.frames[1] == col(0, 1680))
        #expect(d.focusedDisplay == 1)
    }

    @Test func nextAndPreviousStayOnTheMainDisplay() {
        var c = WMConfig()
        c.followMovedWindow = false
        var d = Desk([lap, ext], c)
        d.open(1)
        for n: WindowID in 2 ... 4 {
            d.open(n)
            d.cmd("move-to-workspace \(n)")
        }
        let e = d.cmd("workspace-next")
        #expect(d.current == 2)
        #expect(d.shows == [1: 2, 2: 10])
        #expect(e.focused == [2])
        d.cmd("workspace 4")
        let stop = d.cmd("workspace-next") // 10 is the other display's: not next
        #expect(stop.visible.isEmpty)
        d.cmd("workspace-prev")
        #expect(d.current == 3)
    }

    @Test func nextAndPreviousDoNothingOnTheOtherDisplay() {
        for wrap in [false, true] {
            var c = WMConfig()
            c.wrap = wrap
            c.skipEmpty = false
            var d = Desk([lap, ext], c)
            d.cmd("focus-display next")
            for text in ["workspace-next", "workspace-prev"] {
                let e = d.cmd(text)
                #expect(e.visible.isEmpty, "\(text), wrap \(wrap)")
                #expect(d.current == 10)
            }
            #expect(d.wm.workspaceMap().map(\.number) == [10])
        }
    }

    @Test func theSwipeMapListsTheFocusedDisplaysWorkspaces() {
        var d = Desk([lap, ext])
        #expect(d.wm.workspaceMap().map(\.number) == Array(1 ... 9))
        d.cmd("focus-display next")
        #expect(d.wm.workspaceMap().map(\.number) == [10])
    }

    @Test func workspaceTenIsNothingWithOneDisplay() {
        var h = Harness()
        h.open(1)
        for text in ["workspace 10", "move-to-workspace 10", "workspace 42"] {
            let e = h.cmd(text)
            #expect(e.visible.isEmpty, "\(text)")
        }
        #expect(h.columns() == [[1]])
        #expect(h.wm.workspaceList().map(\.number) == Array(1 ... 9))
    }

    @Test func numbersFromTenParseAndZeroDoesNot() {
        #expect(Command.parse("workspace 10") == .success(.workspace(10)))
        #expect(Command.parse("move-to-workspace 11") == .success(.moveToWorkspace(11)))
        guard case .failure = Command.parse("workspace 0") else {
            Issue.record("workspace 0 parsed")
            return
        }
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
        #expect(d.current == 10)
        #expect(d.columns(10) == [[2]])
        #expect(d.focused == 2)
        #expect(e.frames[2] == ext.frame)
        #expect(e.frames[1] == col(0, 1680)) // alone again on the laptop: full width
        #expect(e.focused == [2])
        #expect(e.warps.map(\.0) == [2])
        // And back: to whichever workspace the laptop shows.
        d.cmd("move-to-display next")
        #expect(d.current == 1)
        #expect(d.columns(1) == [[1], [2]])
    }

    @Test func moveToDisplayCarriesAFloatingWindow() {
        var d = Desk([lap, ext])
        d.open(1)
        d.open(2, resizable: false, frame: rect(0, 0, 400, 300)) // floats, centred on the laptop
        #expect(d.frame(2) == rect(640, 375, 400, 300))
        let e = d.cmd("move-to-display next")
        // The same place relative to the display: centred on the external.
        #expect(e.frames[2] == rect(2760, 570, 400, 300))
        #expect(d.wm.window(2)?.workspace == 10)
    }

    @Test func moveWorkspaceToDisplayIsGone() {
        guard case .failure = Command.parse("move-workspace-to-display next") else {
            Issue.record("move-workspace-to-display still parses")
            return
        }
        #expect(!Command.names.contains("move-workspace-to-display"))
    }

    @Test func displayCommandsDoNothingWithOneDisplay() {
        var h = Harness()
        h.open(1)
        h.open(2)
        for text in ["focus-display next", "focus-display prev", "move-to-display next", "move-to-display prev"] {
            let e = h.cmd(text)
            #expect(e.visible.isEmpty, "\(text)")
        }
        #expect(h.columns() == [[1], [2]])
    }
}

@Suite struct DisplayDragTests {
    /// 1 and 2 side by side on the laptop (workspace 1); 3 on the external (workspace 10).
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
        #expect(d.current == 10) // followed the window to the external
        #expect(d.shows == [1: 1, 2: 10])
        #expect(d.columns(1) == [[1]])
        #expect(d.columns(10) == [[3], [2]])
        #expect(d.wm.window(2)?.workspace == 10)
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
        #expect(d.columns(10) == [[3]])
        #expect(e.frames[2] == before)
    }

    @Test func aWindowDroppedOnTheCurrentDisplayFromAnotherDisplayIsFocused() {
        var d = twoDisplays() // focused on workspace 1, the laptop's
        let e = d.send(.frameReported(3, rect(200, 100, 800, 600), requested: nil))
        #expect(d.current == 1)
        #expect(d.shows == [1: 1, 2: 10])
        #expect(d.columns(1) == [[1], [2], [3]])
        #expect(d.columns(10).isEmpty)
        #expect(d.numbers.contains(10)) // its display is still there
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
        #expect(d.shows == [1: 1, 2: 10])
        #expect(d.columns(1) == [[1]])
        #expect(d.columns(10) == [[3], [2]])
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
        d.cmd("workspace 10")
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
        #expect(d.current == 10)
        #expect(d.focused == 2)
        #expect(e.focused == [2])
        #expect(e.warps.isEmpty)
        #expect(e.setFrames.isEmpty)
        #expect(d.shows == [1: 1, 2: 10])
    }

    @Test func aClickOnAnotherDisplayFocusesThereWithoutAFocusRequest() {
        var d = twoDisplays()
        let e = d.send(.pointerClicked(Point(x: 3000, y: 900)))
        #expect(d.current == 10)
        #expect(e.focused.isEmpty) // the click already did it
        #expect(e.warps.isEmpty)
    }

    @Test func externalFocusOnAnotherDisplayLeavesBothShown() {
        var d = twoDisplays()
        let e = d.send(.focusChanged(2))
        #expect(d.current == 10)
        #expect(e.setFrames.isEmpty)
        #expect(d.shows == [1: 1, 2: 10])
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
    /// 1: two columns on the laptop; 10: three columns on the external, one of them yours at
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

    @Test func unplugAddsTheDisplaysWorkspaceAfterTheMainOnes() {
        var d = working()
        let widths = (0 ..< 3).map { d.wm.columnWidth(workspace: 10, column: $0) }
        let e = d.plug([lap])
        #expect(d.display(of: 10) == 1)
        #expect(d.wm.displayList().map(\.workspaces) == [Array(1 ... 10)])
        #expect(d.current == 10) // where you were working stays in front
        #expect(d.focused == 5)
        #expect(d.shows == [1: 10])
        #expect(d.columns(10) == [[3], [4], [5]])
        #expect((0 ..< 3).map { d.wm.columnWidth(workspace: 10, column: $0) } == widths)
        #expect(d.columns(1) == [[1], [2]]) // hidden now, parked
        #expect(e.setFrames.count == 6)
        // The same columns in view, and the floating window on the laptop, centred as it was.
        #expect(d.frame(5) == rect(560, 0, 1120, 1050))
        #expect(d.frame(6) == rect(540, 325, 600, 400))
    }

    @Test func whileUnpluggedNextAndPreviousReachIt() {
        var d = working()
        d.plug([lap])
        d.cmd("workspace 1")
        d.cmd("workspace-next") // 2–9 are empty
        #expect(d.current == 10)
        #expect(d.wm.workspaceMap().map(\.number) == Array(1 ... 10))
        d.cmd("workspace-prev")
        #expect(d.current == 1)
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

    @Test func switchingWhileUnpluggedStillReturnsItOnReplug() {
        var d = working()
        d.plug([lap])
        d.cmd("workspace 1")
        d.cmd("workspace 10")
        d.cmd("workspace 1")
        d.plug([lap, ext])
        #expect(d.display(of: 10) == 2)
        #expect(d.shows == [1: 1, 2: 10])
        #expect(d.current == 1)
    }

    /// The returning workspace is the current one: it goes back, and focus goes with it.
    @Test func replugWhileTheReturningWorkspaceIsCurrentKeepsFocusOnIt() {
        var d = working()
        d.plug([lap])
        #expect(d.current == 10)
        let e = d.plug([lap, ext])
        #expect(d.current == 10)
        #expect(d.shows == [1: 1, 2: 10])
        #expect(d.focused == 5)
        #expect(d.focusedDisplay == 2)
        #expect(e.focused.isEmpty) // the same window keeps focus
    }

    @Test func anEmptyWorkspaceGoesWithItsDisplay() {
        var d = Desk([lap, ext])
        d.open(1)
        d.plug([lap])
        #expect(d.numbers == Array(1 ... 9))
        #expect(d.shows == [1: 1])
        d.plug([lap, ext])
        #expect(d.shows == [1: 1, 2: 10])
    }

    @Test func aWaitingWorkspaceGoesOnceEmptyAndLeftBehind() {
        var d = working()
        d.plug([lap])
        for id: WindowID in 3 ... 6 { d.send(.windowDisappeared(id)) }
        #expect(d.numbers == Array(1 ... 10)) // still current
        d.cmd("workspace 1")
        #expect(d.numbers == Array(1 ... 9))
        d.plug([lap, ext]) // a new one for it
        #expect(d.shows == [1: 1, 2: 10])
        #expect(d.columns(10).isEmpty)
    }

    @Test func numbersStayPutWhenAnotherDisplayLeaves() {
        var d = Desk([lap, ext, west]) // the external 10, the west monitor 11
        d.cmd("focus-display prev") // to the west
        d.open(1)
        d.cmd("focus-display next")
        d.plug([lap, west]) // the external's empty 10 goes; 11 keeps its number
        #expect(d.numbers == Array(1 ... 9) + [11])
        #expect(d.shows == [1: 1, 3: 11])
        d.plug([lap, ext, west]) // the lowest number free
        #expect(d.shows == [1: 1, 2: 10, 3: 11])
        #expect(d.columns(11) == [[1]])
    }

    @Test func closingTheLidMovesTheOriginAndOpeningItPutsEverythingBack() {
        var d = working()
        let before = d.state
        let floatBefore = d.frame(6)
        d.plug([extAlone]) // lid closed: the monitor is main, at the origin
        #expect(d.shows == [2: 10])
        #expect(d.display(of: 1) == 2)
        #expect(d.wm.displayList().map(\.workspaces) == [Array(1 ... 10)])
        // The floating window stays where it was on the monitor, which has moved by 1680.
        #expect(d.frame(6) == floatBefore.map { rect($0.x - 1680, $0.y, $0.width, $0.height) })
        d.plug([lap, ext])
        #expect(d.state == before)
    }

    @Test func chainedUnplugsReturnInTurn() {
        var d = Desk([lap, ext, west]) // the external 10, the west monitor 11
        d.open(1)
        d.cmd("focus-display next")
        d.open(2)
        d.cmd("focus-display next")
        d.open(3)
        let before = d.state
        d.plug([lap, ext]) // the west monitor goes
        #expect(d.display(of: 11) == 1)
        d.plug([lap]) // then the east
        #expect(Set(d.wm.workspaceList().map(\.screen)) == [1])
        #expect(d.numbers == Array(1 ... 11))
        d.plug([lap, ext])
        #expect(d.display(of: 10) == 2)
        #expect(d.display(of: 11) == 1) // its display is still away
        d.plug([lap, ext, west])
        #expect(d.state == before)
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

    @Test func aWorkspaceMovedToASmallerDisplayKeepsTheSameColumnsInView() {
        var d = Desk([small, fiveK])
        d.cmd("focus-display next")
        for id: WindowID in 1 ... 3 { d.open(id) } // ½ of 3008: 1504; view [2][3]
        #expect(d.wm.viewOffset(workspace: 10) == 1504)
        d.plug([small])
        #expect(d.wm.viewOffset(workspace: 10) == 756)
        #expect(d.frame(2) == rect(0, 0, 756, 982))
        #expect(d.frame(3) == rect(756, 0, 756, 982))
    }

    @Test func aMonitorPluggedInLaterGetsAnEmptyWorkspaceOfItsOwn() {
        var d = Desk([lap])
        d.open(1)
        d.cmd("workspace 2")
        d.open(2)
        d.cmd("workspace 3")
        d.open(3)
        d.cmd("workspace 1")
        d.plug([lap, ext])
        #expect(d.shows == [1: 1, 2: 10]) // nothing moves
        #expect(d.display(of: 2) == 1)
        #expect(d.display(of: 3) == 1)
        #expect(d.columns(10).isEmpty)
    }

    /// The monitor above the laptop: three columns on each and a hidden workspace on the
    /// laptop, then the monitor unplugged and back, and the lid closed and opened.
    @Test func stackedDisplaysKeepEveryWindowOffTheOtherAndComeBack() {
        var d = Desk([lap, extAbove])
        for id: WindowID in 1 ... 3 { d.open(id) }
        d.cmd("workspace 3")
        d.open(7)
        d.cmd("workspace 1") // 3 hidden on the laptop
        d.cmd("focus-display next")
        for id: WindowID in 4 ... 6 { d.open(id) }
        #expect(d.shows == [1: 1, 2: 10])
        // The laptop's off-screen column waits at its left edge, below the monitor's reach;
        // the monitor's, at its own left edge, above the laptop.
        #expect(d.frame(1) == col(-839, 840))
        #expect(d.frame(4) == rect(-1719, -1440, 1280, 1440))
        let before = d.state
        d.plug([lap])
        #expect(d.current == 10)
        d.plug([lap, extAbove])
        #expect(d.state == before)
        d.plug([extAlone]) // the lid closed
        #expect(d.shows == [2: 10])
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

    @Test func aMinimisedWindowKeepsAWaitingWorkspace() {
        var d = Desk([lap, ext])
        d.cmd("focus-display next")
        d.open(1)
        d.send(.windowMinimised(1))
        d.plug([lap])
        d.cmd("workspace 1")
        #expect(d.numbers == Array(1 ... 10))
        d.plug([lap, ext])
        #expect(d.display(of: 10) == 2)
        d.send(.windowRestored(1))
        #expect(d.columns(10) == [[1]])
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
        #expect(!json.contains("\"shown\""))
        #expect(!json.contains("\"home\""))
    }

    @Test func aRestartBringsBackEachDisplaysWorkspace() throws {
        var d = Desk([lap, ext])
        d.open(1)
        d.cmd("workspace 4")
        d.open(3)
        d.cmd("focus-display next")
        d.open(2)
        let snap = try JSONDecoder().decode(WMSnapshot.self, from: try JSONEncoder().encode(d.wm.snapshot()))
        var r = Desk([lap, ext], snapshot: snap)
        r.send(.syncWindows([facts(1), facts(2), facts(3)], focused: nil))
        #expect(r.shows == [1: 4, 2: 10])
        #expect(r.current == 10)
        #expect(r.frame(2) == ext.frame)
        #expect(r.columns(1) == [[1]])
    }

    @Test func aRestartWithoutTheMonitorKeepsItsWorkspaceAndItStillComesBack() throws {
        var d = Desk([lap, ext])
        d.open(1)
        d.cmd("focus-display next")
        d.open(2)
        var r = Desk([lap], snapshot: d.wm.snapshot())
        r.send(.syncWindows([facts(1), facts(2)], focused: nil))
        #expect(r.display(of: 10) == 1)
        #expect(r.columns(10) == [[2]])
        #expect(r.current == 10)
        // Its display goes through another save and restart too, on one display.
        let json = String(decoding: try JSONEncoder().encode(r.wm.snapshot()), as: UTF8.self)
        #expect(json.contains("\"home\":\"\(uuidE)\""))
        var s = Desk([lap], snapshot: r.wm.snapshot())
        s.send(.syncWindows([facts(1), facts(2)], focused: nil))
        s.plug([lap, ext])
        #expect(s.display(of: 10) == 2)
        #expect(s.shows == [1: 1, 2: 10])
        #expect(s.frame(2) == ext.frame)
    }

    @Test func aRestartWithAnotherMonitorGivesItANewWorkspace() {
        var d = Desk([lap, ext])
        d.cmd("focus-display next")
        d.open(2)
        var r = Desk([lap, west], snapshot: d.wm.snapshot())
        r.send(.syncWindows([facts(2)], focused: nil))
        // The external's 10 waits on the laptop; the west monitor takes the next number.
        #expect(r.display(of: 10) == 1)
        #expect(r.display(of: 11) == 3)
        #expect(r.columns(10) == [[2]])
    }

    /// A layout saved when displays shared 1–9: whatever display it named, 1–9 stay on the
    /// main display.
    @Test func aLayoutFromBeforeKeepsOneToNineOnTheMainDisplay() throws {
        var d = Desk([lap])
        d.open(1)
        d.cmd("workspace 2")
        d.open(2)
        d.cmd("workspace 1")
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(d.wm.snapshot())) as? [String: Any])
        var spaces = try #require(json["workspaces"] as? [[String: Any]])
        spaces[0]["display"] = uuidL
        spaces[0]["shown"] = true
        spaces[1]["display"] = uuidE
        spaces[1]["shown"] = true
        spaces[2]["display"] = uuidL
        spaces[2]["returnTo"] = uuidE
        json["workspaces"] = spaces
        let old = try JSONDecoder().decode(WMSnapshot.self, from: JSONSerialization.data(withJSONObject: json))
        var r = Desk([lap, ext], snapshot: old)
        r.send(.syncWindows([facts(1), facts(2)], focused: nil))
        #expect(r.display(of: 2) == 1)
        #expect(r.shows == [1: 1, 2: 10])
        #expect(r.columns(2) == [[2]])
    }

    @Test func aSyncPutsWindowsOnTheWorkspaceOfTheirDisplay() {
        var d = Desk([lap, ext])
        d.send(.syncWindows([facts(1, frame: rect(100, 100, 800, 600)), facts(2, frame: rect(2000, 200, 800, 600))], focused: 1))
        #expect(d.columns(1) == [[1]])
        #expect(d.columns(10) == [[2]])
        // A new window still joins the focused display's workspace.
        d.open(3, frame: rect(2200, 300, 800, 600))
        #expect(d.columns(1) == [[1], [3]])
    }

    /// With one display nothing changes: no workspace beyond 9, and the same effects as ever.
    @Test func oneDisplayHasOnlyOneToNine() {
        var h = Harness()
        let script: [Input] = [
            .windowAppeared(facts(1)), .windowAppeared(facts(2)), .command(.workspace(3)), .windowAppeared(facts(3)),
            .command(.workspaceNext), .command(.workspacePrev), .command(.workspace(4)), .command(.moveToWorkspace(2)),
            .command(.workspacePrevious), .command(.focusDisplay(.next)), .command(.workspace(10)),
            .screensChanged([laptop]), .pointerMoved(Point(x: 300, y: 300)), .tick,
        ]
        for input in script { h.send(input) }
        #expect(h.wm.workspaceList().map(\.number) == Array(1 ... 9))
        #expect(h.wm.displayList().map(\.workspaces) == [Array(1 ... 9)])
    }
}

// MARK: - Floating windows left on a display that goes

/// On `Harness`, not `Desk`: a floating window dragged to another display stays on its own
/// workspace, which `Desk`'s invariants don't allow for.
@Suite struct StrandedFloatTests {
    private let there = rect(2200, 300, 600, 400)

    /// Workspace 1's floating window 2, dragged onto the external display.
    private func dragged() -> Harness {
        var h = Harness(screens: [lap, ext])
        h.open(1)
        h.open(2, resizable: false, frame: rect(100, 100, 600, 400))
        h.send(.frameReported(2, there, requested: nil))
        #expect(h.frame(2) == there)
        return h
    }

    @Test func unpluggingBringsItAlong() throws {
        var h = dragged()
        h.send(.screensChanged([lap]))
        let r = try #require(h.frame(2))
        #expect(lap.visibleFrame.contains(r))
        #expect(r.size == there.size)
    }

    @Test func aDisplayThatOnlyMovedTakesItAlong() {
        var h = dragged()
        let lower = Screen(id: 2, frame: rect(1680, 200, 2560, 1440), uuid: uuidE, name: "LG UltraFine")
        h.send(.screensChanged([lap, lower]))
        #expect(h.frame(2) == rect(2200, 500, 600, 400))
    }

    @Test func theSameDisplaysAgainLeaveItAlone() {
        var h = dragged()
        // Hanging off the edge, too: a wake mustn't pull it in.
        let hanging = rect(4000, 1200, 600, 400)
        h.send(.frameReported(2, hanging, requested: nil))
        h.send(.screensChanged([lap, ext]))
        #expect(h.frame(2) == hanging)
    }

    @Test func aRestartWithoutTheDisplayBringsItBack() throws {
        let h = dragged()
        var r = Harness(screens: [lap], snapshot: h.wm.snapshot())
        r.send(.syncWindows([facts(1), facts(2, resizable: false)], focused: nil))
        let f = try #require(r.frame(2))
        #expect(lap.visibleFrame.contains(f))
    }

    @Test(arguments: ["toggle-float", "toggle-sticky"])
    func aTiledWindowFloatsAgainOnADisplayThatIsThere(command: String) throws {
        var h = dragged()
        h.cmd("toggle-float") // tiled now, remembering where it floated
        h.send(.screensChanged([lap]))
        h.cmd(command)
        let r = try #require(h.frame(2))
        #expect(lap.visibleFrame.contains(r))
    }

    @Test func aTiledWindowMovedToAnotherDisplayFloatsThere() throws {
        var h = Harness(screens: [lap, ext])
        h.open(1)
        h.open(2)
        h.cmd("toggle-float")
        h.cmd("toggle-float")
        h.cmd("move-to-display next")
        h.cmd("toggle-float")
        let r = try #require(h.frame(2))
        #expect(ext.visibleFrame.contains(r))
    }

    @Test func aMinimisedOneComesBackOnADisplayThatIsThere() throws {
        var h = dragged()
        h.send(.windowMinimised(2))
        h.send(.screensChanged([lap]))
        h.send(.windowRestored(2))
        let r = try #require(h.frame(2))
        #expect(lap.visibleFrame.contains(r))
    }
}
