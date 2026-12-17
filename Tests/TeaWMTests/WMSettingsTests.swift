import Foundation
import TeaKit
import TeaWM
import TeaWMCore
import Testing

private let schema = ConfigSchema(modules: [.wm], sections: [WMSettings.section])

private func parse(_ text: String) -> (WMSettings?, [String]) {
    let r = schema.parse(text)
    return (r.config?.section("wm", as: WMSettings.self), r.problems)
}

private func binding(_ s: WMSettings, _ combo: String, superModifiers: KeyCombo.Modifiers = KeyCombo.defaultSuper) -> WMBinding? {
    guard case .success(let c) = KeyCombo.parse(combo, superModifiers: superModifiers) else { return nil }
    return s.bindings.first { $0.combo.bindingKey == c.bindingKey }
}

@Suite struct WMSettingsTests {
    @Test func defaultsReadBackClean() throws {
        let (s, problems) = parse(schema.defaultTOML)
        #expect(problems == [])
        let settings = try #require(s)
        #expect(settings.core == WMConfig())
        #expect(settings.enabled)
        #expect(settings.swipeFingers == 3)
        #expect(settings.swipeDirection == .natural)
        #expect(settings.swipePreview)
        #expect(settings.bindings.count == Command.defaultBindings.count)
    }

    @Test func emptyFileIsTheDefaults() {
        let (s, problems) = parse("")
        #expect(problems == [])
        #expect(s != nil)
        #expect(s == parse(schema.defaultTOML).0)
    }

    /// The dev run's config is the user's real setup; it must stay valid.
    @Test func devConfigIsValid() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "dev-config.toml")
        let text = try String(contentsOf: url, encoding: .utf8)
        let (s, problems) = parse(text)
        #expect(problems == [])
        let settings = try #require(s)
        #expect(settings.core.widthPresets == [0.5])
        #expect(settings.core.newColumnWidth == .auto)
        #expect(settings.core.mouseFollowsFocus == .lazy)
        #expect(settings.core.rules.count == 5)
        #expect(settings.core.rules[2] == WMRule(bundleID: "com.mitchellh.ghostty", workspace: 3))
        #expect(settings.core.rules[3] == WMRule(bundleID: "com.t3tools.t3code", workspace: 4))
        let ctrlCmd: KeyCombo.Modifiers = [.control, .command]
        #expect(binding(settings, "ctrl-1", superModifiers: ctrlCmd)?.command == .workspace(1))
        #expect(binding(settings, "ctrl-shift-9", superModifiers: ctrlCmd)?.command == .moveToWorkspace(9))
        // The super defaults stay alongside.
        #expect(binding(settings, "super-1", superModifiers: ctrlCmd)?.command == .workspace(1))
        #expect(binding(settings, "super-h", superModifiers: ctrlCmd)?.command == .focus(.left))
    }

    @Test func everyKey() throws {
        let (s, problems) = parse("""
        [wm]
        enabled = false
        new_column_width = "1/3"
        width_presets = ["0.25", "1/2"]
        gaps = 8
        outer_padding = 4
        focus_follows_mouse = false
        hover_delay = 0.2
        mouse_follows_focus = "always"
        follow_moved_window = false
        parking_sliver = 2
        close_activation_window = 0.5
        quit_activation_window = 2
        picture_in_picture_rule = false
        bitwarden_passkey_rule = false

        [wm.swipe]
        fingers = 4
        direction = "reversed"
        skip_empty = false
        wrap = true
        preview = false

        [[wm.rules]]
        bundle = "com.apple.finder"
        title = "Info$"
        subrole = "AXDialog"
        layout = "float"
        sticky = true
        native_fullscreen = "ignore"
        """)
        #expect(problems == [])
        let st = try #require(s)
        let c = st.core
        #expect(!st.enabled)
        #expect(c.newColumnWidth == .fraction(1.0 / 3))
        #expect(c.widthPresets == [0.25, 0.5])
        #expect(c.gaps == 8 && c.outerPadding == 4)
        #expect(!c.focusFollowsMouse && c.hoverDelay == 0.2)
        #expect(c.mouseFollowsFocus == .always && !c.followMovedWindow)
        #expect(c.parkingSliver == 2 && c.closeActivationWindow == 0.5 && !c.pictureInPictureRule && !c.bitwardenPasskeyRule)
        #expect(c.quitActivationWindow == 2)
        #expect(st.swipeFingers == 4 && st.swipeDirection == .reversed && !st.swipePreview)
        #expect(!c.skipEmpty && c.wrap)
        #expect(c.rules == [WMRule(bundleID: "com.apple.finder", titlePattern: "Info$", subrole: "AXDialog",
                                   layout: .float, sticky: true, nativeFullscreen: .ignore)])
    }

    @Test func badValuesAreProblemsNamedByKey() {
        let (_, problems) = parse("""
        [wm]
        new_column_width = "half"
        width_presets = ["2/1"]
        mouse_follows_focus = "sometimes"
        colour = "red"

        [wm.swipe]
        direction = "sideways"

        [[wm.rules]]
        bundle = "x"
        title = "(unclosed"
        workspace = 12
        layout = "stack"
        typo = 1
        """)
        #expect(problems.contains { $0.hasPrefix("wm.new_column_width:") })
        #expect(problems.contains { $0.hasPrefix("wm.width_presets:") })
        #expect(problems.contains { $0.hasPrefix("wm.mouse_follows_focus:") })
        #expect(problems.contains("wm.colour: unknown key"))
        #expect(problems.contains { $0.hasPrefix("wm.swipe.direction:") })
        #expect(problems.contains { $0.hasPrefix("wm.rules[0].title: invalid regular expression") })
        #expect(problems.contains { $0.hasPrefix("wm.rules[0].workspace: expected a number from 1 to 9") })
        #expect(problems.contains { $0.hasPrefix("wm.rules[0].layout:") })
        #expect(problems.contains("wm.rules[0].typo: unknown key"))
    }

    @Test func bindingsReplaceDefaultsByKeys() throws {
        let (s, problems) = parse("""
        [keys]
        super = "ctrl-cmd"

        [wm.bindings]
        ctrl-cmd-h = "swap left"
        super-m = "none"
        alt-1 = "workspace 1"
        """)
        #expect(problems == [])
        let st = try #require(s)
        let mods: KeyCombo.Modifiers = [.control, .command]
        // Same keys as super-h, written out: it replaces the default.
        let h = try #require(binding(st, "super-h", superModifiers: mods))
        #expect(h.command == .swap(.left))
        #expect(h.id == "wm.bindings.ctrl-cmd-h")
        #expect(!h.isDefault)
        #expect(binding(st, "super-m", superModifiers: mods) == nil)
        #expect(binding(st, "alt-1", superModifiers: mods)?.command == .workspace(1))
        #expect(st.bindings.count == Command.defaultBindings.count + 1 - 1)
    }

    @Test func badBindings() {
        let (_, problems) = parse("""
        [wm.bindings]
        super-h = "focus sideways"
        super-y = "centr"
        hyper-x = "centre"
        super-u = 3
        """)
        #expect(problems.contains { $0.hasPrefix("wm.bindings.super-h: focus: expected left, right, up or down") })
        #expect(problems.contains { $0.hasPrefix("wm.bindings.super-y:") && $0.contains("did you mean \"centre\"") })
        #expect(problems.contains { $0.hasPrefix("wm.bindings.hyper-x:") })
        #expect(problems.contains { $0.hasPrefix("wm.bindings.super-u: expected a command string") })
    }

    /// A [keybinds] entry on a WM key is a clash `config check` finds, unless the WM is off.
    @Test func clashesWithKeybinds() {
        let clash = """
        [keybinds]
        super-h = "open -a Ghostty"
        """
        #expect(parse(clash).1.contains { $0.contains("already bound") })
        #expect(parse(clash + "\n[wm]\nenabled = false\n").1 == [])
        #expect(parse(clash + "\n[wm.bindings]\nsuper-h = \"none\"\n").1 == [])
    }

    /// Multiple monitors (design 4.6): workspace = display.
    @Test func pins() throws {
        let (s, problems) = parse("""
        [wm.pins]
        2 = "external"
        3 = "Built-in"
        5 = "37d8832a-2d66-02ca-b9f7-8f30a301b230"
        9 = "main"
        """)
        #expect(problems == [])
        let pins = try #require(s).core.pins
        #expect(pins == [2: .external, 3: .builtIn, 5: .uuid("37D8832A-2D66-02CA-B9F7-8F30A301B230"), 9: .main])
    }

    @Test func badPins() {
        let (s, problems) = parse("""
        [wm.pins]
        0 = "main"
        two = "main"
        3 = "left"
        4 = 2
        5 = "external"
        """)
        #expect(problems.contains("wm.pins.0: expected a workspace number from 1 to 9"))
        #expect(problems.contains("wm.pins.two: expected a workspace number from 1 to 9"))
        #expect(problems.contains { $0.hasPrefix("wm.pins.3: expected \"main\", \"built-in\", \"external\" or a display UUID") })
        #expect(problems.contains { $0.hasPrefix("wm.pins.4: expected a display") })
        #expect(problems.count == 4)
        #expect(s?.core.pins == nil || s?.core.pins == [5: .external])
    }

    @Test func nextDisplayKeysAreBoundByDefault() throws {
        let st = try #require(parse("").0)
        #expect(binding(st, "super-tab")?.command == .focusDisplay(.next))
        #expect(binding(st, "super-shift-tab")?.command == .moveToDisplay(.next))
        #expect(binding(st, "super-tab")?.repeats == false)
    }

    @Test func onlyFocusAndSwapRepeat() throws {
        let st = try #require(parse("").0)
        #expect(binding(st, "super-h")?.repeats == true)
        #expect(binding(st, "super-shift-l")?.repeats == true)
        #expect(binding(st, "super-f")?.repeats == false)
        #expect(binding(st, "super-1")?.repeats == false)
    }
}

/// `#expect` can't take a mutating call.
private func feed(_ m: inout GestureMapper, _ samples: [GestureSample]) -> [Command] {
    samples.compactMap { m.gesture($0) }
}

@Suite struct GestureMapperTests {
    @Test func naturalSwipes() {
        let m = GestureMapper()
        #expect(m.command(for: .left) == .focus(.right))
        #expect(m.command(for: .right) == .focus(.left))
        #expect(m.command(for: .up) == .workspaceNext)
        #expect(m.command(for: .down) == .workspacePrev)
    }

    @Test func reversedFlipsHorizontalOnly() {
        let m = GestureMapper(direction: .reversed)
        #expect(m.command(for: .left) == .focus(.left))
        #expect(m.command(for: .right) == .focus(.right))
        #expect(m.command(for: .up) == .workspaceNext)
        #expect(m.command(for: .down) == .workspacePrev)
    }

    /// The preview reads the mapper's progress; feeding stays the only thing that steps.
    @Test func progressIsTheSwipes() {
        var m = GestureMapper()
        let at = { (t: Double, x: Double) in
            GestureSample(time: t, touches: (0 ..< 3).map { Touch(id: $0, x: x + 0.1 * Double($0), y: 0.5) })
        }
        #expect(feed(&m, [at(1, 0.4), at(1.01, 0.37)]) == [])
        #expect(m.swipeProgress(at: 1.01)?.direction == .left)
        #expect(m.swipeProgress(at: 1.01)?.steps == 0)
        #expect(feed(&m, [at(1.02, 0.25)]) == [.focus(.right)])
        #expect(m.swipeProgress(at: 1.02) == SwipeProgress(direction: .left, fraction: 1, steps: 1))
        #expect(m.swipeProgress(at: 1.2) == nil)
    }

    private let sup: KeyCombo.Modifiers = [.control, .command]

    @Test func wheelNotchesStepOnceEach() {
        var m = GestureMapper(superModifiers: sup)
        #expect(m.scroll(ScrollSample(time: 1, deltaX: 0, deltaY: -10, continuous: false, modifiers: sup)) == .workspaceNext)
        #expect(m.scroll(ScrollSample(time: 1.01, deltaX: 0, deltaY: 10, continuous: false, modifiers: sup)) == .workspacePrev)
        #expect(m.scroll(ScrollSample(time: 1.02, deltaX: -10, deltaY: 0, continuous: false, modifiers: sup)) == .focus(.right))
        #expect(m.scroll(ScrollSample(time: 1.03, deltaX: 10, deltaY: 0, continuous: false, modifiers: sup)) == .focus(.left))
        // Without super, nothing.
        #expect(m.scroll(ScrollSample(time: 1.04, deltaX: 0, deltaY: -10, continuous: false)) == nil)
    }

    @Test func oneTrackpadGestureIsOneStep() {
        var m = GestureMapper(superModifiers: sup)
        var out: [Command] = []
        func feed(_ dx: Double, _ phase: ScrollSample.Phase, _ t: Double, momentum: ScrollSample.Momentum = .none) {
            if let c = m.scroll(ScrollSample(time: t, deltaX: dx, deltaY: 0, continuous: true, phase: phase,
                                             momentum: momentum, modifiers: sup)) { out.append(c) }
        }
        feed(-5, .began, 0)
        for i in 1 ... 20 { feed(-8, .changed, Double(i) * 0.01) }
        feed(0, .ended, 0.3)
        for i in 1 ... 10 { feed(-20, .none, 0.3 + Double(i) * 0.01, momentum: .continue) }
        #expect(out == [.focus(.right)])
        // The next gesture steps again.
        feed(5, .began, 1)
        for i in 1 ... 10 { feed(8, .changed, 1 + Double(i) * 0.01) }
        feed(0, .ended, 1.2)
        #expect(out == [.focus(.right), .focus(.left)])
    }
}

@Suite struct WMStatsTests {
    @Test func durationsReadNaturally() {
        #expect(WMStats.duration(0.000_018) == "18 µs")
        #expect(WMStats.duration(0.0019) == "1.9 ms")
        #expect(WMStats.duration(0.005) == "5 ms")
        #expect(WMStats.duration(0.31) == "310 ms")
        #expect(WMStats.duration(1.24) == "1.2 s")
    }

    @Test func figuresAndBudgets() {
        var s = WMStats()
        s.recordCore(0.000_010, kind: "pointerMoved")
        s.recordCore(0.001_900, kind: "syncWindows")
        s.recordCore(0.000_030, kind: "tick")
        s.recordEvent(0.003_200, kind: "refresh (activated)")
        s.recordFrame(app: "T3 Code", latency: 0.061, reachedTarget: true)
        s.recordFrame(app: "T3 Code", latency: 0.310, reachedTarget: true)
        s.recordFrame(app: "Spotify", latency: 0.035, reachedTarget: true)
        s.recordFrame(app: "Helium", latency: 0.9, reachedTarget: false) // parked: not timed
        #expect(s.lines(axTimeouts: [:]) == [
            "core: 3 inputs, avg 647 µs, slowest 1.9 ms (syncWindows)",
            "app events: 1 handled, slowest 3.2 ms (refresh (activated))",
            "frames: 4 written, round trip avg 135 ms, worst 310 ms (T3 Code), 1 short of target",
            "slowest apps: T3 Code 2 frames, avg 186 ms, worst 310 ms; Spotify 1 frame, avg 35 ms, worst 35 ms",
            "AX timeouts: none",
            "budgets: core avg 100 µs, slowest 5 ms; app events 10 ms; frames avg 100 ms, worst 500 ms; AX timeouts 0: over in core avg, frames avg",
        ])
    }

    @Test func overBudgetAndTimeoutsAreNamed() {
        var s = WMStats()
        s.recordCore(0.000_050, kind: "pointerMoved")
        s.recordFrame(app: "T3 Code", latency: 0.7, reachedTarget: true)
        let lines = s.lines(axTimeouts: ["T3 Code": 2, "Spotify": 0, "Helium": 1])
        #expect(lines.contains("AX timeouts: T3 Code 2, Helium 1"))
        #expect(lines.last?.hasSuffix(": over in frames avg, frames worst, AX timeouts") == true)
        #expect(WMStats().lines(axTimeouts: [:]).contains("frames: none written yet"))
    }
}
