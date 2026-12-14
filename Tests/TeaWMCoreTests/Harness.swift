import Foundation
import TeaWMCore
import Testing

// A fake world for the core: one 1680×1050 screen (the laptop, menu bar and Dock hidden),
// a clock that moves on by a second per input unless told otherwise, and the frames the
// adapter would have applied.

let laptop = Screen(id: 1, frame: Rect(x: 0, y: 0, width: 1680, height: 1050))

func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Rect {
    Rect(x: x, y: y, width: w, height: h)
}

/// A full-height column frame on the laptop.
func col(_ x: Double, _ w: Double) -> Rect { rect(x, 0, w, 1050) }

func facts(_ id: WindowID, pid: Int32? = nil, bundle: String? = nil, title: String = "",
           subrole: String = WindowFacts.standardSubrole, resizable: Bool = true,
           frame: Rect = rect(100, 100, 800, 600), minimised: Bool = false, fullscreen: Bool = false) -> WindowFacts {
    WindowFacts(id: id, pid: pid ?? Int32(id) * 10, bundleID: bundle ?? "app.\(id)", title: title, subrole: subrole,
                isResizable: resizable, frame: frame, isMinimised: minimised, isFullscreen: fullscreen)
}

struct Harness {
    var wm: WMCore
    /// The same core with the idle-input shortcut off, fed the same inputs: every test also
    /// checks that the shortcut changes nothing.
    var reference: WMCore
    var time: TimeInterval = 1000
    /// What the windows' frames would be after applying every setFrame.
    var applied: [WindowID: Rect] = [:]

    init(_ config: WMConfig = WMConfig(), screens: [Screen] = [laptop], snapshot: WMSnapshot? = nil) {
        wm = WMCore(config: config, screens: screens, snapshot: snapshot)
        reference = wm
        reference.skipsIdleWork = false
    }

    /// Handles an input `dt` seconds after the last one, checking the invariants every input
    /// must keep: at most one set-frame per window, the same effects and state with and
    /// without the idle-input shortcut, and single-window queries agreeing with the list.
    @discardableResult
    mutating func send(_ input: Input, after dt: TimeInterval = 1,
                       sourceLocation: SourceLocation = #_sourceLocation) -> [Effect] {
        time += dt
        let effects = wm.handle(input, at: time)
        let ids = effects.setFrames.map(\.0)
        #expect(Set(ids).count == ids.count, "more than one set-frame for a window: \(effects)",
                sourceLocation: sourceLocation)
        let expected = reference.handle(input, at: time)
        #expect(effects == expected, "the idle shortcut changed the effects of \(input)", sourceLocation: sourceLocation)
        #expect(wm.targetFrames == reference.targetFrames && wm.snapshot() == reference.snapshot(),
                "the idle shortcut changed the state after \(input)", sourceLocation: sourceLocation)
        for w in wm.windowList() {
            #expect(wm.window(w.id) == w, "window(\(w.id)) differs from windowList()", sourceLocation: sourceLocation)
        }
        for (id, r) in effects.setFrames { applied[id] = r }
        return effects
    }

    @discardableResult
    mutating func open(_ id: WindowID, pid: Int32? = nil, bundle: String? = nil, title: String = "",
                       subrole: String = WindowFacts.standardSubrole, resizable: Bool = true,
                       frame: Rect = rect(100, 100, 800, 600)) -> [Effect] {
        send(.windowAppeared(facts(id, pid: pid, bundle: bundle, title: title, subrole: subrole,
                                   resizable: resizable, frame: frame)))
    }

    /// The adapter reading a window's frame back after applying the last set-frame for it.
    @discardableResult
    mutating func readBack(_ id: WindowID, _ r: Rect, sourceLocation: SourceLocation = #_sourceLocation) -> [Effect] {
        send(.frameReported(id, r, requested: applied[id]), sourceLocation: sourceLocation)
    }

    @discardableResult
    mutating func close(_ id: WindowID, after dt: TimeInterval = 1) -> [Effect] {
        send(.windowDisappeared(id), after: dt)
    }

    @discardableResult
    mutating func cmd(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) -> [Effect] {
        switch Command.parse(text) {
        case .success(let c): return send(.command(c), sourceLocation: sourceLocation)
        case .failure(let e):
            Issue.record("bad command \(text): \(e)", sourceLocation: sourceLocation)
            return []
        }
    }

    var focused: WindowID? { wm.focusedWindow }
    var current: Int { wm.currentWorkspace }
    func frame(_ id: WindowID) -> Rect? { wm.targetFrames[id] }
    func columns(_ n: Int? = nil) -> [[WindowID]] { wm.workspaceList()[(n ?? current) - 1].columns }
    func floating(_ n: Int? = nil) -> [WindowID] { wm.workspaceList()[(n ?? current) - 1].floating }
    func width(_ c: Int, on n: Int? = nil) -> SavedWidth? { wm.columnWidth(workspace: n ?? current, column: c) }
    func info(_ id: WindowID) -> WindowInfo? { wm.window(id) }
}

extension Array where Element == Effect {
    var setFrames: [(WindowID, Rect)] {
        compactMap { if case .setFrame(let id, let r) = $0 { (id, r) } else { nil } }
    }

    var frames: [WindowID: Rect] { Dictionary(setFrames, uniquingKeysWith: { _, b in b }) }

    var focused: [WindowID] {
        compactMap { if case .focus(let id, _) = $0 { id } else { nil } }
    }

    var raisedFullscreen: [WindowID] {
        compactMap { if case .focus(let id, true) = $0 { id } else { nil } }
    }

    var warps: [(WindowID, Rect, FocusReason, Bool)] {
        compactMap {
            if case .warpPointer(let id, let r, let reason, let lazy) = $0 { (id, r, reason, lazy) } else { nil }
        }
    }

    var raised: [[WindowID]] {
        compactMap { if case .raiseFloating(let ids) = $0 { ids } else { nil } }
    }

    var saves: [WMSnapshot] {
        compactMap { if case .save(let s) = $0 { s } else { nil } }
    }

    var ticks: [TimeInterval] {
        compactMap { if case .requestTick(let t) = $0 { t } else { nil } }
    }

    var clearsFocus: Bool { contains(.clearFocus) }

    /// Everything except saves, for "this input did nothing visible".
    var visible: [Effect] { filter { if case .save = $0 { false } else { true } } }
}
