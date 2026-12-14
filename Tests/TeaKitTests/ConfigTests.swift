import TeaKit
import Testing

/// A typed section like the WM's will be, to test module ownership without TeaWM.
private struct FakeWM: Sendable, Equatable {
    var gaps = 0
    var fingers = 3
    var bindings: [String: String] = [:]
}

private let fakeWMSection = ConfigSection(name: "wm", module: .wm, defaults: """
[wm]
gaps = 0

[wm.swipe]
fingers = 3

""") { r in
    var s = FakeWM()
    if let g = r.int("gaps", in: 0...100) { s.gaps = g }
    r.table("swipe") { t in
        if let f = t.int("fingers", in: 3...4) { s.fingers = f }
    }
    r.table("bindings") { t in
        for (name, value) in t.entries() {
            guard case .string(let action) = value else { t.problem(name, "expected an action"); continue }
            guard let combo = t.combo(name, key: name) else { continue }
            t.declareBinding(combo, id: t.name(name))
            s.bindings[name] = action
        }
    }
    return s
}

private let utilsSections = ModuleID.configSections[.utils]!.sorted().map {
    ConfigSection.freeform($0, module: .utils, note: "not read until roadmap step 6")
}

private let teacup = ConfigSchema(modules: [.wm, .utils], sections: [fakeWMSection] + utilsSections)
private let teaWM = ConfigSchema(modules: [.wm], sections: [fakeWMSection])
private let teaUtils = ConfigSchema(modules: [.utils], sections: utilsSections)

@Suite struct ConfigTests {
    @Test func emptyFileIsTheDefaults() {
        let r = teacup.parse("")
        #expect(r.isValid)
        #expect(r.config?.superModifiers == [.control, .option, .command])
        #expect(r.config?.keybinds.isEmpty == true)
        #expect(r.config?.section("wm", as: FakeWM.self) == FakeWM())
    }

    /// `config default` must read back clean, or the nix module's defaults (which mirror it)
    /// would fail their own build-time check.
    @Test func printedDefaultsReadBackClean() {
        for schema in [teacup, teaWM, teaUtils] {
            let r = schema.parse(schema.defaultTOML)
            #expect(r.problems == [])
            #expect(r.config?.superModifiers == KeyCombo.defaultSuper)
        }
        #expect(teacup.defaultTOML.contains("super = \"ctrl-alt-cmd\""))
        #expect(teacup.defaultTOML.contains("[clipboard]"))
        #expect(!teaWM.defaultTOML.contains("[clipboard]"))
    }

    @Test func keybindsUseSuper() throws {
        let r = teacup.parse("""
        [keys]
        super = "ctrl-cmd"

        [keybinds]
        super-shift-f12 = 'date >> "$XDG_STATE_HOME/keybind-fired"'
        alt-space = "open -a Raycast"
        """)
        #expect(r.problems == [])
        let config = try #require(r.config)
        #expect(config.superModifiers == [.control, .command])
        #expect(config.keybinds.map(\.name) == ["alt-space", "super-shift-f12"])
        #expect(config.keybinds[1].combo.modifiers == [.control, .command, .shift])
        #expect(config.keybinds[1].combo.key == "f12")
        #expect(config.keybinds[1].command == "date >> \"$XDG_STATE_HOME/keybind-fired\"")
        #expect(config.keybinds[1].id == "keybinds.super-shift-f12")
    }

    /// dendrix's launcher keys for mac-utils, as nix-darwin's TOML generator writes them
    /// (basic strings, `"` escaped), and as you'd write them by hand.
    @Test func launcherKeybinds() throws {
        let r = teacup.parse(#"""
        [keys]
        super = "ctrl-cmd"

        [keybinds]
        super-b = "open -a Helium"
        super-e = "open -a Finder"
        super-enter = "open -a Ghostty"
        super-t = "open -a \"T3 Code (Beta)\""
        "super-z" = 'open -a Zed'
        """#)
        #expect(r.problems == [])
        let config = try #require(r.config)
        #expect(config.keybinds.map(\.name) == ["super-b", "super-e", "super-enter", "super-t", "super-z"])
        #expect(config.keybinds[2].combo.key == "return")
        #expect(config.keybinds[2].combo.display == "⌃⌘↩")
        #expect(config.keybinds[3].command == #"open -a "T3 Code (Beta)""#)
        #expect(config.keybinds.allSatisfy { $0.combo.modifiers == [.control, .command] })
    }

    @Test func badSuperIsAProblemAndFallsBack() {
        let r = teacup.parse("""
        [keys]
        super = "ctrl-hyper"
        [keybinds]
        super-h = "true"
        """)
        #expect(r.problems == ["keys.super: 'ctrl-hyper': unknown modifier 'hyper' (expected ctrl, alt, shift or cmd)"])
        #expect(r.config?.keybinds.first?.combo.modifiers == KeyCombo.defaultSuper)
        #expect(!r.isValid)
    }

    @Test func badKeybinds() {
        let r = teacup.parse("""
        [keybinds]
        ctrl-cmd-nope = "x"
        ctrl-cmd-a = 1
        ctrl-cmd-b = "  "
        ctrl-cmd-c = "fine"
        """)
        #expect(r.problems == [
            "keybinds.ctrl-cmd-a: expected a command string, found integer",
            "keybinds.ctrl-cmd-b: empty command",
            "keybinds.ctrl-cmd-nope: 'ctrl-cmd-nope': unknown key 'nope'",
        ])
        // What was valid is kept, for a first load with nothing better to fall back on.
        #expect(r.config?.keybinds.map(\.name) == ["ctrl-cmd-c"])
    }

    @Test func unknownSectionsAndKeys() {
        let r = teacup.parse("""
        stray = 1
        [keys]
        super = "ctrl-cmd"
        hyper = "x"
        [nonsense]
        a = 1
        [wm]
        gaps = 4
        gasp = 4
        [wm.swipe]
        finger = 3
        """)
        #expect(r.problems.sorted() == [
            "[nonsense]: unknown section",
            "keys.hyper: unknown key",
            "stray: unknown key (top-level keys go in a section)",
            "wm.gasp: unknown key",
            "wm.swipe.finger: unknown key",
        ])
        #expect(r.config?.section("wm", as: FakeWM.self)?.gaps == 4)
    }

    @Test func wrongTypesAndRanges() {
        let r = teacup.parse("""
        keys = "ctrl-cmd"
        [wm]
        gaps = "wide"
        swipe = 3
        [wm.bindings]
        """)
        #expect(r.problems.sorted() == [
            "keys: should be a table ([keys]), found string",
            "wm.gaps: expected an integer, found string",
            "wm.swipe: expected a table, found integer",
        ])
        #expect(teacup.parse("[wm]\ngaps = 101").problems == ["wm.gaps: must be between 0 and 100"])
        #expect(teacup.parse("[wm.swipe]\nfingers = 2").problems == ["wm.swipe.fingers: must be between 3 and 4"])
    }

    /// Design 2.4: the three apps share one file and each ignores the others' modules, but a
    /// section nobody owns is a typo everywhere.
    @Test func moduleOwnership() {
        let shared = """
        [keys]
        super = "ctrl-cmd"
        [wm]
        gaps = 0
        [caps_lock]
        enabled = true
        hold = "super"
        [clipboard]
        search_mode = "fuzzy"
        """
        #expect(teacup.parse(shared).problems == [])
        #expect(teaWM.parse(shared).problems == [])
        #expect(teaUtils.parse(shared).problems == [])
        // TeaUtils can't judge [wm]'s keys: it has no WM.
        #expect(teaUtils.parse("[wm]\ngasp = 1").problems == [])
        #expect(teaWM.parse("[wm]\ngasp = 1").problems == ["wm.gasp: unknown key"])
        for schema in [teacup, teaWM, teaUtils] {
            #expect(schema.parse("[clipbaord]\nx = 1").problems == ["[clipbaord]: unknown section"])
        }
    }

    /// Stub modules take their sections freeform, arrays of tables included, so nix's
    /// freeform attrs pass the build-time check.
    @Test func freeformSectionsAcceptAnything() {
        let r = teaUtils.parse("""
        [clipboard]
        anything = [1, 2]
        [[clipboard.rules]]
        x = 1
        """)
        #expect(r.problems == [])
    }

    @Test func clashesAcrossSectionsAndModules() {
        let r = teacup.parse("""
        [keys]
        super = "ctrl-cmd"
        [keybinds]
        ctrl-cmd-h = "echo one"
        cmd-ctrl-h = "echo two"
        super-l = "echo three"
        [wm.bindings]
        super-l = "focus right"
        super-j = "focus down"
        """)
        #expect(r.problems == [
            "keybinds.ctrl-cmd-h: ⌃⌘H is already bound by keybinds.cmd-ctrl-h",
            "wm.bindings.super-l: ⌃⌘L is already bound by keybinds.super-l",
        ])
        // The same file is fine for TeaUtils, which has no WM bindings to clash with...
        #expect(teaUtils.parse("[keybinds]\nsuper-l = \"x\"\n[wm.bindings]\nsuper-l = \"focus right\"").problems == [])
    }

    @Test func syntaxErrorKeepsNothing() {
        let r = teacup.parse("[keys]\nsuper = ctrl-cmd\n")
        #expect(r.config == nil)
        #expect(r.problems.count == 1)
        #expect(r.problems[0].hasPrefix("line 2:"))
    }

    /// `[[wm.rules]]`: each table gets its own path, so problems say which entry they're in.
    @Test func arrayOfTables() throws {
        struct Rule: Equatable, Sendable { var bundle: String?; var workspace: Int? }
        let section = ConfigSection(name: "wm", module: .wm, defaults: "[wm]\n") { r in
            r.tables("rules") { _, t in Rule(bundle: t.string("bundle"), workspace: t.int("workspace", in: 1...9)) } ?? []
        }
        let schema = ConfigSchema(modules: [.wm], sections: [section])
        let r = schema.parse("""
        [[wm.rules]]
        bundle = "a"
        workspace = 3

        [[wm.rules]]
        bundle = "b"
        workspace = 12
        typo = true
        """)
        #expect(try #require(r.config).section("wm", as: [Rule].self) == [Rule(bundle: "a", workspace: 3), Rule(bundle: "b")])
        #expect(r.problems.sorted() == ["wm.rules[1].typo: unknown key", "wm.rules[1].workspace: must be between 1 and 9"])
        #expect(schema.parse("[wm]\nrules = 3\n").problems == ["wm.rules: expected an array of tables ([[wm.rules]]), found integer"])
        #expect(schema.parse("[wm]\nrules = [1]\n").problems == ["wm.rules[0]: expected a table, found integer"])
    }

    @Test func staticOwnershipTable() {
        #expect(ModuleID.owning(section: "wm") == .wm)
        #expect(ModuleID.owning(section: "caps_lock") == .utils)
        #expect(ModuleID.owning(section: "keys") == nil)
        #expect(ModuleID.owning(command: "wm") == .wm)
        #expect(ModuleID.owning(command: "clip") == .utils)
        #expect(ModuleID.owning(command: "status") == nil)
    }
}
