import Foundation
import TeaKit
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

    @Test func laterSectionsAreStillFreeForm() {
        let (_, problems) = parse("""
        [clipboard]
        search_mode = "fuzzy"
        anything = 1

        [colour]
        format = "hex"

        [suspend]
        prevent_display_sleep = true
        """)
        #expect(problems == [])
    }

    /// Another app's view: TeaWM.app skips the utilities' sections rather than judging them.
    @Test func otherAppsSkipTheseSections() {
        let wmOnly = ConfigSchema(modules: [.wm], sections: [])
        #expect(wmOnly.parse("[caps_lock]\nenabled = true\n[scroll]\nreverse_mouse = 1\n").problems == [])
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
    }
}
