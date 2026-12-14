import TeaKit
import Testing

@Suite struct KeyComboTests {
    private func combo(_ s: String, super sup: KeyCombo.Modifiers = KeyCombo.defaultSuper,
                       requireModifier: Bool = true) -> KeyCombo? {
        try? KeyCombo.parse(s, superModifiers: sup, requireModifier: requireModifier).get()
    }

    private func error(_ s: String, super sup: KeyCombo.Modifiers = KeyCombo.defaultSuper) -> String? {
        if case .failure(let e) = KeyCombo.parse(s, superModifiers: sup) { return e.message }
        return nil
    }

    @Test func plainCombos() {
        let c = combo("ctrl-cmd-h")
        #expect(c?.keyCode == 0x04)
        #expect(c?.modifiers == [.control, .command])
        #expect(c?.display == "⌃⌘H")
        #expect(combo("cmd-ctrl-h")?.bindingKey == c?.bindingKey)
        #expect(combo("CTRL-Cmd-H")?.bindingKey == c?.bindingKey)
        #expect(combo("control-command-option-shift-a")?.modifiers == [.control, .command, .option, .shift])
        #expect(combo("opt-a")?.modifiers == [.option])
        #expect(combo("alt-a")?.modifiers == [.option])
    }

    /// The names the design uses, AeroSpace-style.
    @Test func aerospaceKeyNames() {
        let cases: [(String, UInt16)] = [
            ("super-enter", 0x24), ("super-backtick", 0x32), ("super-period", 0x2F), ("super-comma", 0x2B),
            ("super-tab", 0x30), ("super-1", 0x12), ("super-9", 0x19), ("super-0", 0x1D),
            ("super-minus", 0x1B), ("super-equal", 0x18), ("super-slash", 0x2C), ("super-backslash", 0x2A),
            ("super-semicolon", 0x29), ("super-quote", 0x27), ("super-leftSquareBracket", 0x21),
            ("super-rightSquareBracket", 0x1E), ("super-space", 0x31), ("super-esc", 0x35),
            ("super-backspace", 0x33), ("super-forwardDelete", 0x75), ("super-left", 0x7B),
            ("super-down", 0x7D), ("super-up", 0x7E), ("super-right", 0x7C), ("super-pageUp", 0x74),
            ("super-pageDown", 0x79), ("super-home", 0x73), ("super-end", 0x77), ("super-keypad0", 0x52),
            ("super-keypad9", 0x5C), ("super-keypadEnter", 0x4C), ("super-keypadMinus", 0x4E),
            ("super-f1", 0x7A), ("super-f12", 0x6F), ("super-f20", 0x5A), ("super-sectionSign", 0x0A),
        ]
        for (text, code) in cases {
            #expect(combo(text)?.keyCode == code, "\(text)")
        }
        #expect(combo("ctrl--")?.keyCode == 0x1B)
    }

    @Test func superUsesTheDefinedModifiers() {
        let ctrlCmd: KeyCombo.Modifiers = [.control, .command]
        #expect(combo("super-h")?.modifiers == [.control, .option, .command]) // built-in default
        #expect(combo("super-h", super: ctrlCmd)?.modifiers == ctrlCmd)
        #expect(combo("super-shift-1", super: ctrlCmd)?.modifiers == [.control, .command, .shift])
        #expect(combo("shift-super-1", super: ctrlCmd)?.modifiers == [.control, .command, .shift])
        // Overlap with super's own modifiers is harmless.
        #expect(combo("super-ctrl-h", super: ctrlCmd)?.modifiers == ctrlCmd)
        // super can be any non-empty set, even a single modifier.
        #expect(combo("super-h", super: [.option])?.modifiers == [.option])
        // The same keys written two ways clash.
        #expect(combo("super-h", super: ctrlCmd)?.bindingKey == combo("ctrl-cmd-h")?.bindingKey)
    }

    @Test func superDefinitions() throws {
        #expect(try KeyCombo.parseModifiers("ctrl-cmd").get() == [.control, .command])
        #expect(try KeyCombo.parseModifiers("ctrl-alt-cmd").get() == KeyCombo.defaultSuper)
        #expect(try KeyCombo.parseModifiers("shift").get() == [.shift])
        #expect(throws: KeyCombo.ParseError.self) { try KeyCombo.parseModifiers("").get() }
        #expect(throws: KeyCombo.ParseError.self) { try KeyCombo.parseModifiers("super").get() }
        #expect(throws: KeyCombo.ParseError.self) { try KeyCombo.parseModifiers("ctrl-super").get() }
        #expect(throws: KeyCombo.ParseError.self) { try KeyCombo.parseModifiers("ctrl-h").get() }
        #expect(throws: KeyCombo.ParseError.self) { try KeyCombo.parseModifiers("ctrl+cmd").get() }
        #expect(KeyCombo.defaultSuper.configName == "ctrl-alt-cmd")
    }

    @Test func rejectsBadCombos() {
        #expect(error("ctrl-cmd-nope")?.contains("unknown key 'nope'") == true)
        #expect(error("hyper-h")?.contains("unknown modifier 'hyper'") == true)
        #expect(error("ctrl+cmd+h")?.contains("ctrl-cmd-h") == true)
        #expect(error("h")?.contains("needs at least one modifier") == true)
        #expect(error("ctrl-cmd")?.contains("ends in a modifier") == true)
        #expect(error("super")?.contains("ends in a modifier") == true)
        #expect(error("")?.contains("no key") == true)
        #expect(error("ctrl--h")?.contains("empty modifier") == true)
        // Function keys may stand alone; other keys may when sent rather than bound.
        #expect(combo("f12")?.modifiers == [])
        #expect(combo("escape", requireModifier: false) != nil)
    }

    /// Caps lock, fn, numeric pad and left/right bits don't change what matches.
    @Test func eventFlagNormalisation() {
        let shift: UInt64 = 0x2_0000, ctrl: UInt64 = 0x4_0000, alt: UInt64 = 0x8_0000, cmd: UInt64 = 0x10_0000
        let caps: UInt64 = 0x1_0000, numpad: UInt64 = 0x20_0000, fn: UInt64 = 0x80_0000, help: UInt64 = 0x40_0000
        let leftCtrl: UInt64 = 0x1, leftCmd: UInt64 = 0x8, nonCoalesced: UInt64 = 0x100
        #expect(KeyCombo.Modifiers(eventFlags: ctrl | cmd) == [.control, .command])
        #expect(KeyCombo.Modifiers(eventFlags: ctrl | cmd | caps | numpad | fn | help | leftCtrl | leftCmd | nonCoalesced)
            == [.control, .command])
        #expect(KeyCombo.Modifiers(eventFlags: shift | alt) == [.shift, .option])
        #expect(KeyCombo.Modifiers(eventFlags: caps | fn) == [])
        let all: KeyCombo.Modifiers = [.control, .option, .shift, .command]
        #expect(KeyCombo.Modifiers(eventFlags: all.eventFlags) == all)
    }
}

@Suite struct BindingTableTests {
    private func combo(_ s: String) -> KeyCombo { try! KeyCombo.parse(s, superModifiers: [.control, .command]).get() }

    @Test func matchesIgnoringCapsFnAndNumpad() {
        var r = BindingRegistrar()
        r.register(binding: combo("super-left"), id: "wm.focus-left") {}
        r.register(binding: combo("super-shift-f12"), id: "keybinds.test") {}
        let table = r.build()
        #expect(table.count == 2)
        let ctrlCmd: UInt64 = 0x4_0000 | 0x10_0000
        // Arrow keys arrive with fn and numeric pad set; caps lock may be on.
        #expect(table.match(keyCode: 0x7B, eventFlags: ctrlCmd | 0x80_0000 | 0x20_0000)?.id == "wm.focus-left")
        #expect(table.match(keyCode: 0x7B, eventFlags: ctrlCmd | 0x1_0000)?.id == "wm.focus-left")
        #expect(table.match(keyCode: 0x6F, eventFlags: ctrlCmd | 0x2_0000)?.id == "keybinds.test")
        // Extra or missing modifiers don't match: other apps keep those keys.
        #expect(table.match(keyCode: 0x7B, eventFlags: ctrlCmd | 0x2_0000) == nil)
        #expect(table.match(keyCode: 0x7B, eventFlags: 0x10_0000) == nil)
        #expect(table.match(keyCode: 0x7C, eventFlags: ctrlCmd) == nil)
        #expect(BindingTable.empty.match(keyCode: 0x7B, eventFlags: ctrlCmd) == nil)
    }

    @Test func firstClaimWinsAndClashesAreProblems() {
        var r = BindingRegistrar()
        #expect(r.register(binding: combo("ctrl-cmd-h"), id: "keybinds.ctrl-cmd-h") {})
        #expect(!r.register(binding: combo("super-h"), id: "wm.bindings.super-h") {})
        #expect(r.problems == ["wm.bindings.super-h: ⌃⌘H is already bound by keybinds.ctrl-cmd-h"])
        #expect(r.build().sorted.map(\.id) == ["keybinds.ctrl-cmd-h"])
    }

    @Test func rebuildingIsAtomic() {
        var a = BindingRegistrar()
        a.register(binding: combo("super-a"), id: "a") {}
        let first = a.build()
        var b = BindingRegistrar()
        b.register(binding: combo("super-b"), id: "b") {}
        let second = b.build()
        // A built table never changes; the old one stays whole for an event already reading it.
        #expect(first.sorted.map(\.id) == ["a"])
        #expect(second.sorted.map(\.id) == ["b"])
    }
}

/// Modifier sets that are sent rather than listened for, such as `[caps_lock] hold`.
@Suite struct SentModifierTests {
    let ctrlCmd: KeyCombo.Modifiers = [.control, .command]

    @Test func superMeansTheDefinedModifiers() throws {
        #expect(try KeyCombo.parseModifiers("super", superModifiers: ctrlCmd).get() == ctrlCmd)
        #expect(try KeyCombo.parseModifiers("super-shift", superModifiers: ctrlCmd).get() == [.control, .command, .shift])
        #expect(try KeyCombo.parseModifiers("ctrl-cmd-opt", superModifiers: ctrlCmd).get() == [.control, .command, .option])
    }

    @Test func rejectsKeysAndNothing() {
        #expect(throws: KeyCombo.ParseError.self) { try KeyCombo.parseModifiers("ctrl-v", superModifiers: ctrlCmd).get() }
        #expect(throws: KeyCombo.ParseError.self) { try KeyCombo.parseModifiers("", superModifiers: ctrlCmd).get() }
        guard case .failure(let e) = KeyCombo.parseModifiers("ctrl+cmd", superModifiers: ctrlCmd) else {
            Issue.record("ctrl+cmd parsed")
            return
        }
        #expect(e.message == "'ctrl+cmd': join keys with '-', e.g. 'ctrl-cmd'")
    }

    @Test func readerResolvesSuperFromKeys() throws {
        let schema = ConfigSchema(modules: [], sections: [
            ConfigSection(name: "t", module: nil, defaults: "") { r in r.modifiersValue("hold") ?? [] },
        ])
        let r = schema.parse("[keys]\nsuper = \"ctrl-cmd\"\n[t]\nhold = \"super\"\n")
        #expect(r.problems == [])
        #expect(r.config?.section("t", as: KeyCombo.Modifiers.self) == ctrlCmd)
    }
}

@Suite struct ScrollDeltaTests {
    @Test func reversingFlipsAllThreeDeltas() {
        let d = ScrollDeltas(lines: 2, fixedPoint: 1.5, points: -12)
        #expect(d.reversed == ScrollDeltas(lines: -2, fixedPoint: -1.5, points: 12))
        #expect(d.reversed.reversed == d)
    }

    @Test func flipsCombine() {
        #expect(ScrollFlip.both == [.vertical, .horizontal])
        #expect(!ScrollFlip([]).contains(.vertical))
    }
}
