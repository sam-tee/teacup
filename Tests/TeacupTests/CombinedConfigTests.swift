import Foundation
import TeaKit
import TeaUtils
import TeaWM
import Testing

/// The config as `Teacup.app` (and `teacup config check`) reads it: both modules' sections,
/// so a hotkey on a key the window manager binds is a problem. Neither split app can see that
/// on its own; the nix module runs this check too when `split = true`.
@MainActor private var schema: ConfigSchema {
    let modules: [TeaModule] = [WMModule(), UtilsModule()]
    return ConfigSchema(modules: [.wm, .utils], sections: modules.flatMap(\.configSections))
}

@MainActor @Suite struct CombinedConfigTests {
    @Test func defaultsHaveNoClash() {
        #expect(schema.parse(schema.defaultTOML).problems == [])
        #expect(schema.parse("").problems == [])
    }

    /// The colour picker's default, `ctrl-cmd-p`, is `super-p` with your `super`; the WM binds
    /// nothing on `p`.
    @Test func colourHotkeyIsFreeWithEitherSuper() {
        #expect(schema.parse("[keys]\nsuper = \"ctrl-cmd\"\n").problems == [])
        #expect(schema.parse("[keys]\nsuper = \"ctrl-alt-cmd\"\n").problems == [])
    }

    @Test func aWMBindingOnTheColourHotkeyIsAProblem() {
        let problems = schema.parse("""
        [keys]
        super = "ctrl-cmd"

        [wm.bindings]
        super-p = "centre"
        """).problems
        #expect(problems == ["colour.hotkey: ⌃⌘P is already bound by wm.bindings.super-p"])
    }

    /// The launcher keys miss every WM default.
    @Test func launcherKeysAreFree() {
        let problems = schema.parse(#"""
        [keys]
        super = "ctrl-cmd"

        [keybinds]
        super-b = "open -a Helium"
        super-e = "open -a Finder"
        super-enter = "open -a Ghostty"
        super-t = "open -a \"T3 Code (Beta)\""
        super-z = "open -a Zed"

        [clipboard]
        hotkey = "ctrl-shift-v"
        search_mode = "fuzzy"

        [caps_lock]
        enabled = true
        tap = "escape"
        hold = "ctrl-cmd"
        """#).problems
        #expect(problems == [])
    }

    @Test func devConfigIsValid() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "dev-config.toml")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(schema.parse(text).problems == [])
        // With the commented launcher keys switched on, as testing-stage-6c section 6 does
        // (they may be on already, if you're in the middle of that section).
        let live = text.replacingOccurrences(of: "\n# super-", with: "\nsuper-")
        let r = schema.parse(live)
        #expect(r.problems == [])
        #expect(r.config?.keybinds.map(\.name).contains("super-enter") == true)
    }
}
