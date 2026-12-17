import Foundation
import TeaKit
import TeaWMCore

/// One WM key binding after merging the defaults with `[wm.bindings]`.
public struct WMBinding: Equatable, Sendable {
    /// `wm.bindings.<combo as written>`, for problems and `status`.
    public var id: String
    public var combo: KeyCombo
    public var command: Command
    /// Whether it came from `Command.defaultBindings` rather than the config.
    public var isDefault: Bool

    /// Holding the key repeats moves and swaps; toggles and switches fire once.
    public var repeats: Bool {
        switch command {
        case .focus, .swap: true
        default: false
        }
    }
}

/// The `[wm]` section (design 5.1), as `config.section("wm", as: WMSettings.self)` returns it.
public struct WMSettings: Equatable, Sendable {
    public enum SwipeDirection: String, Sendable, CaseIterable {
        /// Paneru's: fingers moving left focus the column to the right, like dragging the strip.
        case natural
        case reversed
    }

    /// `[wm] enabled`. The menu's switch overrides it for the session only.
    public var enabled = true
    public var core = WMConfig()
    /// `[wm.swipe] fingers`.
    public var swipeFingers = 3
    /// `[wm.swipe] direction`, horizontal swipes only.
    public var swipeDirection = SwipeDirection.natural
    /// `[wm.swipe] preview`: show where a swipe will land while the fingers move.
    public var swipePreview = true
    /// The defaults with `[wm.bindings]` applied, sorted by id.
    public var bindings: [WMBinding] = []

    public init() {}

    /// Rules use these TOML keys; the core's own problems name the same ones.
    static let ruleKeys = ["bundle", "title", "subrole", "layout", "sticky", "workspace", "native_fullscreen"]

    public static let section = ConfigSection(name: "wm", module: .wm, defaults: defaultsTOML) { r in
        read(&r)
    }

    static func read(_ r: inout SectionReader) -> WMSettings {
        var s = WMSettings()
        var c = WMConfig()
        if let v = r.bool("enabled") { s.enabled = v }
        if let v = r.string("new_column_width") {
            if let w = WMConfig.parseNewColumnWidth(v) {
                c.newColumnWidth = w
            } else {
                r.problem("new_column_width", "expected \"auto\" or a fraction such as \"1/2\" or \"0.5\", found \"\(v)\"")
            }
        }
        if let list = r.strings("width_presets") {
            var presets: [Double] = []
            for item in list {
                if let f = WMConfig.parseFraction(item) {
                    presets.append(f)
                } else {
                    r.problem("width_presets", "\"\(item)\" isn't a fraction above 0 and at most 1 (\"1/2\", \"0.5\")")
                }
            }
            c.widthPresets = presets
        }
        if let v = r.double("gaps", in: 0 ... 500) { c.gaps = v }
        if let v = r.double("outer_padding", in: 0 ... 500) { c.outerPadding = v }
        if let v = r.bool("focus_follows_mouse") { c.focusFollowsMouse = v }
        if let v = r.double("hover_delay", in: 0 ... 5) { c.hoverDelay = v }
        if let v = r.string("mouse_follows_focus") {
            if let m = MouseFollowsFocus(rawValue: v) {
                c.mouseFollowsFocus = m
            } else {
                r.problem("mouse_follows_focus", "expected \"off\", \"lazy\" or \"always\", found \"\(v)\"")
            }
        }
        if let v = r.bool("follow_moved_window") { c.followMovedWindow = v }
        if let v = r.double("parking_sliver", in: 1 ... 40) { c.parkingSliver = v }
        if let v = r.double("close_activation_window", in: 0 ... 5) { c.closeActivationWindow = v }
        if let v = r.double("quit_activation_window", in: 0 ... 5) { c.quitActivationWindow = v }
        if let v = r.bool("picture_in_picture_rule") { c.pictureInPictureRule = v }
        if let v = r.bool("bitwarden_passkey_rule") { c.bitwardenPasskeyRule = v }

        r.table("swipe") { t in
            if let v = t.int("fingers", in: 3 ... 5) { s.swipeFingers = v }
            if let v = t.string("direction") {
                if let d = SwipeDirection(rawValue: v) {
                    s.swipeDirection = d
                } else {
                    t.problem("direction", "expected \"natural\" or \"reversed\", found \"\(v)\"")
                }
            }
            if let v = t.bool("skip_empty") { c.skipEmpty = v }
            if let v = t.bool("wrap") { c.wrap = v }
            if let v = t.bool("preview") { s.swipePreview = v }
        }

        c.rules = r.tables("rules") { _, t in readRule(&t) } ?? []
        r.table("pins") { t in c.pins = readPins(&t) }

        // The core's own checks, for whatever the readers above let through. Rule problems
        // were reported per rule already.
        for p in c.problems() where !p.hasPrefix("rules[") {
            let (key, message) = split(p)
            r.problem(key, message)
        }
        s.core = c

        var bindings: [WMBinding] = []
        r.table("bindings") { t in bindings = readBindings(&t) }
        s.bindings = bindings
        if s.enabled {
            // So `config check` finds clashes with [keybinds] before anything is registered,
            // as the app would when it registers them.
            for b in bindings { r.declareBinding(b.combo, id: b.id) }
        }
        return s
    }

    static func readRule(_ t: inout SectionReader) -> WMRule {
        var rule = WMRule()
        rule.bundleID = t.string("bundle")
        rule.titlePattern = t.string("title")
        rule.subrole = t.string("subrole")
        if let v = t.string("layout") {
            if let l = RuleLayout(rawValue: v) {
                rule.layout = l
            } else {
                t.problem("layout", "expected \"tile\" or \"float\", found \"\(v)\"")
            }
        }
        rule.sticky = t.bool("sticky")
        // Range-checked by the rule's own problems, which give the message below.
        if let v = t.value("workspace") {
            if case .int(let n) = v { rule.workspace = n } else { t.problem("workspace", "expected an integer, found \(v.typeName)") }
        }
        if let v = t.string("native_fullscreen") {
            if let p = NativeFullscreenPolicy(rawValue: v) {
                rule.nativeFullscreen = p
            } else {
                t.problem("native_fullscreen", "expected \"placeholder\" or \"ignore\", found \"\(v)\"")
            }
        }
        for p in rule.problems() {
            let (key, message) = split(p)
            t.problem(key, message)
        }
        if rule.workspace.map({ !(1 ... WMCore.workspaceCount).contains($0) }) == true { rule.workspace = nil }
        return rule
    }

    /// `[wm.pins]`: workspace number = display (design 4.6), e.g. `2 = "external"`.
    static func readPins(_ t: inout SectionReader) -> [Int: DisplayRef] {
        var pins: [Int: DisplayRef] = [:]
        for (name, value) in t.entries() {
            guard let n = Int(name), (1 ... WMCore.workspaceCount).contains(n) else {
                t.problem(name, "expected a workspace number from 1 to \(WMCore.workspaceCount)")
                continue
            }
            guard case .string(let text) = value else {
                t.problem(name, "expected a display: \"main\", \"built-in\", \"external\" or a display UUID, found \(value.typeName)")
                continue
            }
            guard let d = DisplayRef.parse(text) else {
                t.problem(name, "expected \"main\", \"built-in\", \"external\" or a display UUID (`wm displays` lists them), found \"\(text)\"")
                continue
            }
            pins[n] = d
        }
        return pins
    }

    /// The design 4.1 defaults, then `[wm.bindings]`: an entry replaces the default on the
    /// same keys (by what the keyboard sends, so `ctrl-cmd-h` replaces `super-h` when super is
    /// ctrl-cmd), and `"none"` removes it.
    static func readBindings(_ t: inout SectionReader) -> [WMBinding] {
        var byKey: [BindingKey: WMBinding] = [:]
        for d in Command.defaultBindings {
            guard case .success(let combo) = KeyCombo.parse(d.combo, superModifiers: t.superModifiers),
                  case .success(let command) = Command.parse(d.command) else { continue }
            byKey[combo.bindingKey] = WMBinding(id: t.name(d.combo), combo: combo, command: command, isDefault: true)
        }
        var seen: [BindingKey: String] = [:]
        for (name, value) in t.entries() {
            guard case .string(let text) = value else {
                t.problem(name, "expected a command string such as \"focus left\", found \(value.typeName)")
                continue
            }
            guard let combo = t.combo(name, key: name) else { continue }
            if let other = seen[combo.bindingKey] {
                t.problem(name, "\(combo.display) is already bound by \(t.name(other))")
                continue
            }
            seen[combo.bindingKey] = name
            if text.trimmingCharacters(in: .whitespaces) == "none" {
                byKey[combo.bindingKey] = nil
                continue
            }
            switch Command.parse(text) {
            case .success(let command):
                byKey[combo.bindingKey] = WMBinding(id: t.name(name), combo: combo, command: command, isDefault: false)
            case .failure(let e):
                t.problem(name, e.message)
            }
        }
        return byKey.values.sorted { $0.id < $1.id }
    }

    /// "key: message" → ("key", "message").
    static func split(_ line: String) -> (String, String) {
        guard let r = line.range(of: ": ") else { return ("", line) }
        return (String(line[..<r.lowerBound]), String(line[r.upperBound...]))
    }

    static let defaultsTOML: String = {
        let binds = Command.defaultBindings.map { "# \($0.combo) = \"\($0.command)\"" }.joined(separator: "\n")
        return """
        [wm]
        # Off: the app runs without managing windows. The menu's switch turns it off for the
        # session only.
        enabled = true
        # "auto": one column is full width, two are half each, later ones open at half.
        # A fraction ("1/2", "0.5") gives every new column that width and resizes nothing.
        new_column_width = "auto"
        # super-r steps through these, smallest first.
        width_presets = ["1/3", "1/2", "2/3"]
        gaps = 0                        # points, between columns and stacked windows
        outer_padding = 0               # points, around the strip
        focus_follows_mouse = true
        hover_delay = 0.12              # seconds the pointer rests before hover focuses
        mouse_follows_focus = "lazy"    # "off", "lazy" (only if outside) or "always"
        follow_moved_window = true      # move-to-workspace takes you along
        picture_in_picture_rule = true  # PiP windows float on every workspace
        bitwarden_passkey_rule = true   # Bitwarden browser passkey windows float
        # parking_sliver = 1            # points left on screen; macOS needs at least 1
        # close_activation_window = 0.3 # seconds after a close in which an app activation is macOS's
        # quit_activation_window = 1.5  # the same, if it emptied the workspace and nothing was pressed since; 0 is off

        [wm.swipe]
        fingers = 3
        direction = "natural"           # fingers left focus right; or "reversed"
        skip_empty = true               # workspace-next/-prev skip empty workspaces
        wrap = false                    # and stop at 1 and 9
        preview = true                  # show where a swipe will land while the fingers move

        [wm.bindings]
        # Command strings, as for `wm …` on the command line. An entry replaces the default on
        # the same keys; "none" removes one. The defaults:
        \(binds)

        [wm.pins]
        # Workspaces that always show on one display. A display is "main" (the one with the
        # menu bar), "built-in", "external" (the first that isn't built in) or a display UUID
        # from `wm displays`. A pinned workspace whose display isn't connected waits on the
        # main display. None by default:
        # 2 = "external"
        # 5 = "37D8832A-2D66-02CA-B9F7-8F30A301B230"

        # [[wm.rules]]                  # in order; later rules win field by field
        # bundle = "com.mitchellh.ghostty"
        # title = "^Settings$"          # regular expression, searched anywhere in the title
        # subrole = "AXDialog"          # unset: standard windows only
        # layout = "tile"               # or "float"
        # sticky = false                # on every workspace (floats)
        # workspace = 3                 # home workspace, applied once per window
        # native_fullscreen = "placeholder"  # or "ignore"

        """
    }()
}
