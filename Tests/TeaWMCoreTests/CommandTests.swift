import Foundation
import TeaWMCore
import Testing

@Suite struct CommandParserTests {
    private func error(_ text: String) -> String? {
        if case .failure(let e) = Command.parse(text) { return e.message }
        return nil
    }

    @Test func parsesEveryCommand() throws {
        let cases: [(String, Command)] = [
            ("focus left", .focus(.left)), ("focus down", .focus(.down)), ("swap up", .swap(.up)),
            ("swap right", .swap(.right)), ("centre", .centre), ("cycle-width", .cycleWidth),
            ("toggle-full-width", .toggleFullWidth), ("fill-screen", .fillScreen),
            ("toggle-float", .toggleFloat), ("consume", .consume), ("expel", .expel),
            ("workspace 3", .workspace(3)), ("move-to-workspace 4", .moveToWorkspace(4)),
            ("workspace-previous", .workspacePrevious), ("workspace-next", .workspaceNext),
            ("workspace-prev", .workspacePrev), ("focus-window 11487", .focusWindow(11487)),
            ("toggle-sticky", .toggleSticky), ("focus-display next", .focusDisplay(.next)),
            ("move-to-display prev", .moveToDisplay(.prev)), ("workspace 10", .workspace(10)),
        ]
        for (text, command) in cases {
            #expect(try Command.parse(text).get() == command, "\(text)")
            // The canonical text reads back as the same command.
            #expect(try Command.parse(command.description).get() == command)
        }
        #expect(cases.count == Command.names.count + 3) // focus, swap and workspace appear twice
    }

    @Test func toleratesExtraWhitespaceAndTakesCLIWords() throws {
        #expect(try Command.parse("  focus\tleft  ").get() == .focus(.left))
        #expect(try Command.parse(words: ["move-to-workspace", "9"]).get() == .moveToWorkspace(9))
    }

    @Test func explainsUnknownCommandsWithASuggestion() {
        let e = error("center")
        #expect(e?.contains("unknown command \"center\"") == true)
        #expect(e?.contains("did you mean \"centre\"") == true)
        #expect(e?.contains("expected one of: focus, swap") == true)
        #expect(error("workspace-prevous")?.contains("did you mean \"workspace-previous\"") == true)
        #expect(error("frobnicate")?.contains("did you mean") == false)
    }

    @Test func explainsBadArguments() {
        #expect(error("focus sideways") == "focus: expected left, right, up or down, found \"sideways\"")
        #expect(error("focus") == "focus: missing argument; usage: focus left|right|up|down")
        #expect(error("focus left right") == "focus: too many arguments; usage: focus left|right|up|down")
        #expect(error("workspace 0") == "workspace: expected a workspace number, 1 or more, found \"0\"")
        #expect(error("workspace -1") != nil)
        #expect(error("move-to-workspace two") != nil)
        #expect(error("centre now") == "centre: takes no arguments, found \"now\"")
        #expect(error("focus-window abc") == "focus-window: expected a window ID (a whole number), found \"abc\"")
        #expect(error("")?.hasPrefix("empty command") == true)
        #expect(error("focus-display left") == "focus-display: expected next or prev, found \"left\"")
        #expect(error("move-to-display") == "move-to-display: missing argument; usage: move-to-display next|prev")
        #expect(error("Focus left") != nil) // case-sensitive, like config keys
    }

    @Test func defaultBindingsFollowTheDesign() throws {
        var table: [String: String] = [:]
        for b in Command.defaultBindings {
            #expect(table[b.combo] == nil, "\(b.combo) bound twice")
            table[b.combo] = b.command
            // Every default must parse, or the adapter would register a broken binding.
            _ = try Command.parse(b.command).get()
        }
        #expect(table["super-h"] == "focus left")
        #expect(table["super-j"] == "focus down")
        #expect(table["super-k"] == "focus up")
        #expect(table["super-l"] == "focus right")
        #expect(table["super-shift-h"] == "swap left")
        #expect(table["super-shift-l"] == "swap right")
        #expect(table["super-m"] == "centre")
        #expect(table["super-r"] == "cycle-width")
        #expect(table["super-f"] == "toggle-full-width")
        #expect(table["super-shift-f"] == "fill-screen")
        #expect(table["super-v"] == "toggle-float")
        #expect(table["super-period"] == "consume")
        #expect(table["super-comma"] == "expel")
        #expect(table["super-backtick"] == "workspace-previous")
        #expect(table["super-1"] == "workspace 1")
        #expect(table["super-9"] == "workspace 9")
        #expect(table["super-shift-4"] == "move-to-workspace 4")
        // 10: the first extra display's own workspace, or the main display's once it's away.
        #expect(table["super-0"] == "workspace 10")
        #expect(table["super-shift-0"] == "move-to-workspace 10")
        // Multiple monitors (roadmap step 5).
        #expect(table["super-tab"] == "focus-display next")
        #expect(table["super-shift-tab"] == "move-to-display next")
        #expect(table.count == 8 + 8 + 2 + 20)
    }
}

@Suite struct WMConfigTests {
    @Test func defaultsMatchTheDesign() {
        let c = WMConfig()
        #expect(c.newColumnWidth == .auto)
        let presets: [Double] = [1.0 / 3, 0.5, 2.0 / 3]
        #expect(c.widthPresets == presets)
        #expect(c.gaps == 0 && c.outerPadding == 0)
        #expect(c.focusFollowsMouse)
        #expect(c.mouseFollowsFocus == .lazy)
        #expect(c.followMovedWindow)
        #expect(c.skipEmpty && !c.wrap)
        #expect(c.parkingSliver == 1)
        #expect(c.closeActivationWindow == 0.3 && c.quitActivationWindow == 1.5)
        #expect(c.pictureInPictureRule)
        #expect(c.bitwardenPasskeyRule)
        #expect(c.effectiveRules == [WMRule.pictureInPicture, WMRule.bitwardenPasskey])
        #expect(c.problems().isEmpty)
    }

    @Test func parsesFractions() {
        #expect(WMConfig.parseFraction("1/2") == 0.5)
        #expect(WMConfig.parseFraction(" 2 / 3 ") == 2.0 / 3)
        #expect(WMConfig.parseFraction("0.25") == 0.25)
        #expect(WMConfig.parseFraction("1") == 1)
        for bad in ["0", "3/2", "a/b", "1/0", "", "-1/2", "half"] {
            #expect(WMConfig.parseFraction(bad) == nil, "\(bad)")
        }
        #expect(WMConfig.parseNewColumnWidth("auto") == .auto)
        #expect(WMConfig.parseNewColumnWidth("1/2") == .fraction(0.5))
        #expect(WMConfig.parseNewColumnWidth("wide") == nil)
    }

    @Test func reportsProblemsForConfigCheck() {
        var c = WMConfig()
        c.widthPresets = [0.5, 1.5]
        c.newColumnWidth = .fraction(0)
        c.parkingSliver = 0
        c.rules = [WMRule(bundleID: "a"), WMRule(titlePattern: "(", workspace: 12)]
        let p = c.problems()
        #expect(p.contains("width_presets: 1.5 isn't a fraction above 0 and at most 1"))
        #expect(p.contains { $0.hasPrefix("new_column_width:") })
        #expect(p.contains { $0.hasPrefix("parking_sliver:") })
        #expect(p.contains("rules[1].title: invalid regular expression \"(\""))
        #expect(p.contains("rules[1].workspace: expected a number from 1 to 9, found 12"))
        #expect(!p.contains { $0.hasPrefix("rules[0]") })
    }

    @Test func pictureInPictureRuleMatchesBrowserTitles() {
        let pip = WMRule.pictureInPicture
        for title in ["Picture in Picture", "Picture-in-picture", "Picture in picture", "PicturePicture"] {
            #expect(pip.matches(facts(1, title: title)), "\(title)")
        }
        for title in ["Pictures", "Photos", "picture in picture"] {
            #expect(!pip.matches(facts(1, title: title)), "\(title)")
        }
    }

    @Test func bitwardenPasskeyRuleMatchesTheExtensionWindow() {
        let rule = WMRule.bitwardenPasskey
        #expect(rule.matches(facts(1, bundle: "net.imput.helium", title: "Bitwarden")))
        for title in ["Bitwarden Vault", "Bitwarden Passkey", "My Bitwarden", "Bitwarden — Helium"] {
            #expect(!rule.matches(facts(1, bundle: "net.imput.helium", title: title)), "\(title)")
        }
    }

    @Test func geometryHelpers() {
        #expect(rect(0.4, 0.6, 559.7, 100.2).rounded() == rect(0, 1, 560, 100))
        #expect(rect(1600, 900, 400, 400).clamped(into: laptop.frame) == rect(1280, 650, 400, 400))
        #expect(rect(0, 0, 3000, 2000).clamped(into: laptop.frame) == laptop.frame)
        // Half-open, so neighbouring columns never both claim the pointer.
        #expect(col(0, 840).contains(Point(x: 839.9, y: 10)))
        #expect(!col(0, 840).contains(Point(x: 840, y: 10)))
    }
}

extension WMRule {
    /// Exposed for tests through a window that would or wouldn't be floated by it.
    func matches(_ f: WindowFacts) -> Bool {
        var config = WMConfig()
        config.pictureInPictureRule = false
        config.rules = [WMRule(bundleID: bundleID, titlePattern: titlePattern, subrole: subrole, layout: .float)]
        var wm = WMCore(config: config, screens: [laptop])
        _ = wm.handle(.windowAppeared(f), at: 0)
        return wm.window(f.id)?.layout == .floating
    }
}
