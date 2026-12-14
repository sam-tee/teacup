import Foundation
import TeaKit
import TeaUtilsCore
@testable import TeaUtils
import Testing

@MainActor private let module = UtilsModule()
@MainActor private var schema: ConfigSchema { ConfigSchema(modules: [.utils], sections: module.configSections) }

@MainActor private func parse(_ text: String) -> (TeaConfig?, [String]) {
    let r = schema.parse(text)
    return (r.config, r.problems)
}

@MainActor @Suite struct UtilsSettingsTests {
    @Test func defaultsReadBackClean() throws {
        let (c, problems) = parse(schema.defaultTOML)
        #expect(problems == [])
        let config = try #require(c)
        let caps = try #require(config.section("caps_lock", as: CapsLockSettings.self))
        #expect(caps == CapsLockSettings())
        #expect(!caps.enabled)
        #expect(caps.tap.key == "escape" && caps.tap.modifiers.isEmpty)
        #expect(caps.hold == KeyCombo.defaultSuper) // mac-utils' ctrl-cmd-opt
        #expect(caps.timeoutMs == 200)
        #expect(config.section("scroll", as: ScrollSettings.self)?.reverseMouse == true)
        #expect(config.section("cleaner", as: CleanerSettings.self) == CleanerSettings())
        let clip = try #require(config.section("clipboard", as: ClipboardSettings.self))
        #expect(clip == ClipboardSettings())
        #expect(clip.hotkey?.display == "⌃⇧V") // mac-utils' [hotkeys] clipboard
        #expect(clip.searchMode == .exact && clip.historySize == 200 && clip.ignoreTypes.count == 5)
        let colour = try #require(config.section("colour", as: ColourSettings.self))
        #expect(colour == ColourSettings())
        #expect(colour.format == .hex)
        #expect(colour.hotkey?.display == "⌃⌘P") // mac-utils' [hotkeys] colour
        let suspend = try #require(config.section("suspend", as: SuspendSettings.self))
        #expect(suspend == SuspendSettings())
        #expect(suspend.preventDisplaySleep && suspend.hotkey == nil)
        #expect(config.section("cleaner", as: CleanerSettings.self)?.hotkey == nil)
    }

    @Test func emptyFileIsTheDefaults() throws {
        let (c, problems) = parse("")
        #expect(problems == [])
        let config = try #require(c)
        #expect(config.section("caps_lock", as: CapsLockSettings.self) == CapsLockSettings())
        #expect(config.section("cleaner", as: CleanerSettings.self)?.timeout == 60)
    }

    /// dendrix's settings: `hold = super`, with `[keys] super = "ctrl-cmd"`.
    @Test func holdSuperFollowsKeysSuper() throws {
        let (c, problems) = parse("""
        [keys]
        super = "ctrl-cmd"

        [caps_lock]
        enabled = true
        tap = "escape"
        hold = "super"
        """)
        #expect(problems == [])
        let caps = try #require(c?.section("caps_lock", as: CapsLockSettings.self))
        #expect(caps.enabled)
        #expect(caps.hold == [.control, .command])
    }

    @Test func holdDefaultsToSuperToo() throws {
        let (c, _) = parse("[keys]\nsuper = \"ctrl-cmd\"\n")
        #expect(c?.section("caps_lock", as: CapsLockSettings.self)?.hold == [.control, .command])
    }

    @Test func everyKey() throws {
        let (c, problems) = parse("""
        [caps_lock]
        enabled = true
        tap = "ctrl-space"
        hold = "super-shift"
        timeout_ms = 150

        [scroll]
        reverse_mouse = false

        [cleaner]
        timeout = 120
        exit_hold = 3.5
        """)
        #expect(problems == [])
        let config = try #require(c)
        let caps = try #require(config.section("caps_lock", as: CapsLockSettings.self))
        #expect(caps.tap.key == "space" && caps.tap.modifiers == [.control])
        #expect(caps.hold == KeyCombo.defaultSuper.union(.shift))
        #expect(caps.timeoutMs == 150)
        #expect(config.section("scroll", as: ScrollSettings.self)?.reverseMouse == false)
        #expect(config.section("cleaner", as: CleanerSettings.self)?.timeout == 120)
        #expect(config.section("cleaner", as: CleanerSettings.self)?.exitHold == 3.5)
    }

    @Test func badValuesKeepTheDefaultsAndSaySo() throws {
        let (c, problems) = parse("""
        [caps_lock]
        tap = "nope"
        hold = "ctrl-v"
        timeout_ms = 0
        colour = "blue"

        [scroll]
        reverse_mouse = "yes"

        [cleaner]
        timeout = 2
        exit_hold = 0
        """)
        #expect(problems.count == 7, "\(problems)")
        #expect(problems.contains("caps_lock.tap: 'nope': unknown key 'nope'"))
        #expect(problems.contains { $0.hasPrefix("caps_lock.hold: 'ctrl-v': unknown modifier 'v'") })
        #expect(problems.contains("caps_lock.timeout_ms: must be between 10 and 5000"))
        #expect(problems.contains("caps_lock.colour: unknown key"))
        #expect(problems.contains("scroll.reverse_mouse: expected true or false, found string"))
        #expect(problems.contains("cleaner.timeout: must be between 5.0 and 600.0"))
        let config = try #require(c)
        #expect(config.section("caps_lock", as: CapsLockSettings.self) == CapsLockSettings())
        #expect(config.section("cleaner", as: CleanerSettings.self) == CleanerSettings())
    }

    /// Every section is typed now: nothing is free-form any more.
    @Test func noSectionIsFreeForm() {
        let (_, problems) = parse("""
        [colour]
        shade = "teal"

        [suspend]
        forever = true
        """)
        #expect(problems == ["colour.shade: unknown key", "suspend.forever: unknown key"])
    }

    /// Another app's view: TeaWM.app skips the utilities' sections rather than judging them.
    @Test func otherAppsSkipTheseSections() {
        let wmOnly = ConfigSchema(modules: [.wm], sections: [])
        #expect(wmOnly.parse("[caps_lock]\nenabled = true\n[scroll]\nreverse_mouse = 1\n[clipboard]\nhotkey = 3\n[colour]\nformat = 1\n[suspend]\nx = 2\n").problems == [])
    }

    /// Everything the module declares is in TeaKit's tables, as `checkModules` requires at
    /// start-up.
    @Test func sectionsAndCommandsAreRegistered() {
        let sections = Set(module.configSections.map(\.name))
        #expect(sections == ModuleID.configSections[.utils])
        #expect(Set(module.commands.map(\.name)).isSubset(of: ModuleID.commands[.utils] ?? []))
        #expect(module.configSections.allSatisfy { $0.module == .utils })
    }

    /// The dev run's config is meant to be the real setup, with mac-utils stopped.
    @Test func devConfigIsValid() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "dev-config.toml")
        let text = try String(contentsOf: url, encoding: .utf8)
        let (c, problems) = parse(text)
        #expect(problems == [])
        let config = try #require(c)
        let caps = try #require(config.section("caps_lock", as: CapsLockSettings.self))
        #expect(caps.enabled)
        #expect(caps.tap.key == "escape")
        #expect(caps.hold == [.control, .command])
        #expect(config.section("scroll", as: ScrollSettings.self)?.reverseMouse == true)
        let clip = try #require(config.section("clipboard", as: ClipboardSettings.self))
        #expect(clip.searchMode == .fuzzy)
        #expect(clip.hotkey?.display == "⌃⇧V")
        #expect(clip.enabled && clip.historySize == 200 && clip.pollInterval == 0.5 && clip.maxItemMB == 20)
        #expect(clip.ignoreTypes == ClipFilter.defaultIgnoredTypes)
        // mac-utils' default, which is super-p here.
        #expect(config.section("colour", as: ColourSettings.self)?.hotkey?.modifiers == [.control, .command])
    }
}

/// `[colour]`, `[suspend]` and `[cleaner] hotkey`: mac-utils' keys, with its `[hotkeys]`
/// moved into each section.
@MainActor @Suite struct ColourSuspendSettingsTests {
    @Test func everyKey() throws {
        let (c, problems) = parse("""
        [keys]
        super = "ctrl-cmd"

        [colour]
        format = "hsl"
        hotkey = "super-shift-c"

        [suspend]
        prevent_display_sleep = false
        hotkey = "super-shift-s"

        [cleaner]
        hotkey = "super-shift-k"
        """)
        #expect(problems == [])
        let config = try #require(c)
        let colour = try #require(config.section("colour", as: ColourSettings.self))
        #expect(colour.format == .hsl)
        #expect(colour.hotkey?.display == "⌃⇧⌘C")
        let suspend = try #require(config.section("suspend", as: SuspendSettings.self))
        #expect(!suspend.preventDisplaySleep)
        #expect(suspend.hotkey?.display == "⌃⇧⌘S")
        #expect(config.section("cleaner", as: CleanerSettings.self)?.hotkey?.display == "⌃⇧⌘K")
    }

    @Test func badValues() throws {
        let (c, problems) = parse("""
        [colour]
        format = "cmyk"
        hotkey = "p"

        [suspend]
        prevent_display_sleep = "yes"
        hotkey = "super-nope"
        """)
        #expect(problems.count == 4, "\(problems)")
        #expect(problems.contains(#"colour.format: expected "hex", "rgb", "hsl", "json", found "cmyk""#))
        #expect(problems.contains { $0.hasPrefix("colour.hotkey: ") })
        #expect(problems.contains("suspend.prevent_display_sleep: expected true or false, found string"))
        #expect(problems.contains { $0.hasPrefix("suspend.hotkey: ") })
        let config = try #require(c)
        #expect(config.section("colour", as: ColourSettings.self) == ColourSettings())
        #expect(config.section("suspend", as: SuspendSettings.self) == SuspendSettings())
    }

    @Test func emptyHotkeyIsNone() throws {
        let (c, problems) = parse("[colour]\nhotkey = \"\"\n")
        #expect(problems == [])
        #expect(try #require(c?.section("colour", as: ColourSettings.self)).hotkey == nil)
    }

    /// Hotkeys are TeaKit bindings: on keys `[keybinds]` or another hotkey has, a problem.
    /// `super-p` is `ctrl-cmd-p` once `super` is ⌃⌘.
    @Test func hotkeyClashesAreProblems() {
        let (_, problems) = parse("""
        [keys]
        super = "ctrl-cmd"

        [keybinds]
        super-p = "echo"

        [suspend]
        hotkey = "ctrl-shift-v"
        """)
        #expect(problems.count == 2, "\(problems)")
        #expect(problems.contains("colour.hotkey: ⌃⌘P is already bound by keybinds.super-p"))
        #expect(problems.contains("suspend.hotkey: ⌃⇧V is already bound by clipboard.hotkey"))
        let (_, none) = parse("[keybinds]\nsuper-p = \"echo\"\n[colour]\nhotkey = \"\"\n")
        #expect(none == [])
    }
}

/// `[clipboard]`, with mac-utils' config tests ported (`overridesAndWarnings`,
/// `configParsesSearchMode`).
@MainActor @Suite struct ClipboardSettingsTests {
    private func clip(_ text: String) -> (ClipboardSettings?, [String]) {
        let (c, problems) = parse(text)
        return (c?.section("clipboard", as: ClipboardSettings.self), problems)
    }

    @Test func everyKey() throws {
        let (c, problems) = clip("""
        [clipboard]
        enabled = false
        hotkey = "super-v"
        history_size = 50
        poll_interval = 0.25
        store_images = false
        store_files = false
        max_item_mb = 1.5
        search_mode = "regexp"
        ignore_apps = ["com.example"]
        ignore_regex = ['^\\d{6}$']
        ignore_types = ["x.private"]
        """)
        #expect(problems == [])
        let s = try #require(c)
        #expect(!s.enabled)
        #expect(s.hotkey?.modifiers == KeyCombo.defaultSuper && s.hotkey?.key == "v")
        #expect(s.historySize == 50 && s.pollInterval == 0.25 && s.maxItemMB == 1.5)
        #expect(!s.storeImages && !s.storeFiles)
        #expect(s.searchMode == .regexp)
        #expect(s.ignoreApps == ["com.example"] && s.ignoreRegex == ["^\\d{6}$"] && s.ignoreTypes == ["x.private"])
    }

    @Test func overridesAndProblems() throws {
        let (c, problems) = clip("""
        [clipboard]
        history_size = 50
        ignore_apps = ["com.example"]
        ignore_regex = ["(", "ok"]
        poll_interval = "fast"
        """)
        #expect(problems.count == 2, "\(problems)")
        #expect(problems.contains("clipboard.ignore_regex: invalid regular expression '('"))
        #expect(problems.contains("clipboard.poll_interval: expected a number, found string"))
        let s = try #require(c)
        #expect(s.historySize == 50)
        #expect(s.ignoreApps == ["com.example"])
        #expect(s.ignoreRegex == ["ok"]) // the bad pattern is dropped, the rest kept
        #expect(s.pollInterval == 0.5)
    }

    @Test func searchMode() throws {
        let (good, goodProblems) = clip("[clipboard]\nsearch_mode = \"fuzzy\"\n")
        #expect(good?.searchMode == .fuzzy)
        #expect(goodProblems == [])
        let (bad, badProblems) = clip("[clipboard]\nsearch_mode = \"fzf\"\n")
        #expect(bad?.searchMode == .exact)
        #expect(badProblems == [#"clipboard.search_mode: expected "exact", "fuzzy", "regexp", found "fzf""#])
    }

    @Test func emptyHotkeyIsNone() throws {
        let (c, problems) = clip("[clipboard]\nhotkey = \"\"\n")
        #expect(problems == [])
        #expect(try #require(c).hotkey == nil)
    }

    @Test func badHotkeyKeepsTheDefault() throws {
        let (c, problems) = clip("[clipboard]\nhotkey = \"v\"\n")
        #expect(problems.count == 1, "\(problems)")
        #expect(problems.first?.hasPrefix("clipboard.hotkey: ") == true)
        #expect(try #require(c).hotkey == ClipboardSettings.defaultHotkey)
    }

    /// The hotkey is a TeaKit binding: two on the same keys are a problem, as for any other.
    @Test func hotkeyClashesAreProblems() {
        let (_, problems) = clip("""
        [keybinds]
        ctrl-shift-v = "echo"
        """)
        #expect(problems == ["clipboard.hotkey: ⌃⇧V is already bound by keybinds.ctrl-shift-v"])
        let (_, off) = clip("""
        [keybinds]
        ctrl-shift-v = "echo"
        [clipboard]
        enabled = false
        """)
        #expect(off == [])
    }

    @Test func rangesAreChecked() {
        let (_, problems) = clip("""
        [clipboard]
        history_size = 0
        poll_interval = 0.01
        max_item_mb = 0
        """)
        #expect(problems.count == 3, "\(problems)")
        #expect(problems.allSatisfy { $0.contains("must be between") })
    }
}
