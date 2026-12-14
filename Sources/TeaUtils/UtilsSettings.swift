import Foundation
import TeaKit
import TeaUtilsCore

/// `[caps_lock]`: Caps Lock tap-hold, as `config.section("caps_lock", as: CapsLockSettings.self)`
/// returns it. Key names and defaults are mac-utils', except `hold`, which defaults to `super`
/// (mac-utils' `ctrl-cmd-opt` is the built-in `super`).
public struct CapsLockSettings: Equatable, Sendable {
    /// Off by default: it remaps Caps Lock on every keyboard while the app runs.
    public var enabled = false
    /// Sent when Caps Lock is tapped, optionally with modifiers.
    public var tap = KeyCombo(keyCode: 0x35, modifiers: [], key: "escape")
    /// Held while Caps Lock is held; `super` is resolved when the config is read.
    public var hold: KeyCombo.Modifiers
    /// Held longer than this, or another key pressed first, is a hold.
    public var timeoutMs = 200

    public init(hold: KeyCombo.Modifiers = KeyCombo.defaultSuper) {
        self.hold = hold
    }

    public static let section = ConfigSection(name: "caps_lock", module: .utils, defaults: defaultsTOML) { r in
        read(&r)
    }

    static func read(_ r: inout SectionReader) -> CapsLockSettings {
        var s = CapsLockSettings(hold: r.superModifiers)
        if let v = r.bool("enabled") { s.enabled = v }
        if let v = r.comboValue("tap", requireModifier: false) { s.tap = v }
        if let v = r.modifiersValue("hold") { s.hold = v }
        if let v = r.int("timeout_ms", in: 10 ... 5000) { s.timeoutMs = v }
        return s
    }

    static let defaultsTOML = """
    [caps_lock]
    # Tap-hold Caps Lock (Accessibility). Maps Caps Lock to F18 on every keyboard while it's
    # on, so Caps Lock itself stops toggling; quitting or turning it off takes the mapping off.
    enabled = false
    tap = "escape"                  # sent when tapped; may have modifiers, e.g. "ctrl-space"
    hold = "super"                  # held while held: super, or modifiers such as "ctrl-alt-cmd"
    timeout_ms = 200                # held longer, or another key pressed first, is a hold

    """
}

/// `[scroll]`: reverse mouse scroll. mac-utils kept this as a menu switch remembered in its
/// state file, on unless switched off; here the config says it and the menu's switch
/// overrides it until the app quits.
public struct ScrollSettings: Equatable, Sendable {
    /// Mouse wheels scroll the opposite way to macOS's Natural scrolling setting; trackpads
    /// and the Magic Mouse are left alone.
    public var reverseMouse = true

    public init() {}

    public static let section = ConfigSection(name: "scroll", module: .utils, defaults: defaultsTOML) { r in
        read(&r)
    }

    static func read(_ r: inout SectionReader) -> ScrollSettings {
        var s = ScrollSettings()
        if let v = r.bool("reverse_mouse") { s.reverseMouse = v }
        return s
    }

    static let defaultsTOML = """
    [scroll]
    # Mouse wheels scroll the other way to macOS's Natural scrolling; trackpads and the
    # Magic Mouse don't change. The menu's switch overrides this until the app quits.
    reverse_mouse = true

    """
}

/// `[cleaner]`: the keyboard cleaner, as mac-utils has it, plus `hotkey` (mac-utils'
/// `[hotkeys] cleaner`).
public struct CleanerSettings: Equatable, Sendable {
    /// Seconds before the keyboard unlocks on its own.
    public var timeout = 60.0
    /// Seconds both ⌘ keys must be held to unlock.
    public var exitHold = 2.0
    /// Starts cleaning; none by default, as in mac-utils.
    public var hotkey: KeyCombo?

    public static let hotkeyID = "cleaner.hotkey"

    public init() {}

    public static let section = ConfigSection(name: "cleaner", module: .utils, defaults: defaultsTOML) { r in
        read(&r)
    }

    static func read(_ r: inout SectionReader) -> CleanerSettings {
        var s = CleanerSettings()
        if let v = r.double("timeout", in: CleanerUnlock.timeoutRange) { s.timeout = v }
        if let v = r.double("exit_hold", in: 0.5 ... 30) { s.exitHold = v }
        s.hotkey = r.hotkey(s.hotkey, id: hotkeyID)
        return s
    }

    static let defaultsTOML = """
    [cleaner]
    timeout = 60                    # seconds until the keyboard unlocks on its own (5–600)
    exit_hold = 2                   # seconds to hold both ⌘ keys to unlock
    hotkey = ""                     # starts cleaning, e.g. "super-shift-k"; "" for none

    """
}

/// `[clipboard]`: clipboard history. Key names and defaults are mac-utils', plus `enabled`,
/// and `hotkey`, which was mac-utils' `[hotkeys] clipboard`: TeaKit has no `[hotkeys]`
/// section (each module keeps its bindings in its own section, as `[wm.bindings]` does), so
/// the colour picker's is `[colour] hotkey` in the same way.
public struct ClipboardSettings: Equatable, Sendable {
    /// Record copies and take the hotkey. Off, nothing is polled or written.
    public var enabled = true
    /// Opens (or closes) the history popup; nil for none (`hotkey = ""`).
    public var hotkey: KeyCombo? = ClipboardSettings.defaultHotkey
    /// Unpinned items kept; the oldest go first. Pinned items don't count.
    public var historySize = 200
    /// Seconds between looks at the pasteboard (macOS has no change notification).
    public var pollInterval = 0.5
    public var storeImages = true
    public var storeFiles = true
    /// Representations larger than this are skipped.
    public var maxItemMB = 20.0
    /// Bundle IDs whose copies are never recorded.
    public var ignoreApps: [String] = []
    /// Text matching any of these regular expressions is never recorded.
    public var ignoreRegex: [String] = []
    /// Pasteboard types that mark a copy as private; the nspasteboard.org markers are always
    /// ignored on top.
    public var ignoreTypes = ClipFilter.defaultIgnoredTypes
    /// How the popup matches what you type; `clip list --search` too.
    public var searchMode = SearchMode.exact

    public static let defaultHotkey: KeyCombo? = KeyCombo(keyCode: 0x09, modifiers: [.control, .shift], key: "v")
    /// The binding's id in problems and `status`.
    public static let hotkeyID = "clipboard.hotkey"

    public init() {}

    public static let section = ConfigSection(name: "clipboard", module: .utils, defaults: defaultsTOML) { r in
        read(&r)
    }

    static func read(_ r: inout SectionReader) -> ClipboardSettings {
        var s = ClipboardSettings()
        if let v = r.bool("enabled") { s.enabled = v }
        if let text = r.string("hotkey") {
            s.hotkey = text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : r.combo(text, key: "hotkey") ?? s.hotkey
        }
        if let v = r.int("history_size", in: 1 ... 100_000) { s.historySize = v }
        if let v = r.double("poll_interval", in: 0.05 ... 10) { s.pollInterval = v }
        if let v = r.bool("store_images") { s.storeImages = v }
        if let v = r.bool("store_files") { s.storeFiles = v }
        if let v = r.double("max_item_mb", in: 0.01 ... 1024) { s.maxItemMB = v }
        if let v = r.strings("ignore_apps") { s.ignoreApps = v }
        if let v = r.strings("ignore_regex") {
            s.ignoreRegex = v.filter { pattern in
                guard (try? NSRegularExpression(pattern: pattern)) == nil else { return true }
                r.problem("ignore_regex", "invalid regular expression '\(pattern)'")
                return false
            }
        }
        if let v = r.strings("ignore_types") { s.ignoreTypes = v }
        if let v = r.string("search_mode") {
            if let m = SearchMode(rawValue: v) {
                s.searchMode = m
            } else {
                r.problem("search_mode", "expected \(SearchMode.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")), found \"\(v)\"")
            }
        }
        // So `config check` finds a clash with [keybinds] or the WM's keys before anything is
        // registered, as the app would when it registers it.
        if s.enabled, let combo = s.hotkey { r.declareBinding(combo, id: hotkeyID) }
        return s
    }

    static let defaultsTOML = """
    [clipboard]
    # Clipboard history (Accessibility, for the hotkey and for pasting). Stays off while
    # mac-utils runs. Stored in $XDG_DATA_HOME/teacup/clipboard/history.sqlite.
    enabled = true
    hotkey = "ctrl-shift-v"         # opens the history popup; "" for none
    history_size = 200              # unpinned items kept
    poll_interval = 0.5             # seconds between clipboard checks
    store_images = true
    store_files = true
    max_item_mb = 20                # skip representations larger than this
    search_mode = "exact"           # popup search: exact, fuzzy (ranked) or regexp
    ignore_apps = []                # bundle IDs, e.g. ["com.1password.1password"]
    ignore_regex = []               # e.g. ['^\\d{6}$'] to skip 2FA codes
    # Pasteboard types that mark a copy as private. The nspasteboard.org
    # Transient/Concealed/AutoGenerated types are always ignored.
    ignore_types = [
      "com.agilebits.onepassword",
      "com.typeit4me.clipping",
      "de.petermaurer.TransientPasteboardType",
      "Pasteboard generator type",
      "net.antelle.keeweb",
    ]

    """
}

/// `[colour]`: the colour picker. `format` is mac-utils'; `hotkey` was its `[hotkeys] colour`,
/// with the same default, `ctrl-cmd-p`: `super-p` when `super` is ⌃⌘, as in your setup, and
/// on no key the window manager binds by default whatever `super` is.
public struct ColourSettings: Equatable, Sendable {
    /// What `colour` prints, and copies, when `--format` isn't given. The menu and the hotkey
    /// always copy hex, as in mac-utils.
    public var format = ColourFormat.hex
    /// Opens (or closes) the picker; nil for none.
    public var hotkey: KeyCombo? = ColourSettings.defaultHotkey

    public static let defaultHotkey: KeyCombo? = KeyCombo(keyCode: 0x23, modifiers: [.control, .command], key: "p")
    public static let hotkeyID = "colour.hotkey"

    public init() {}

    public static let section = ConfigSection(name: "colour", module: .utils, defaults: defaultsTOML) { r in
        read(&r)
    }

    static func read(_ r: inout SectionReader) -> ColourSettings {
        var s = ColourSettings()
        if let v = r.string("format") {
            if let f = ColourFormat(rawValue: v) {
                s.format = f
            } else {
                r.problem("format", "expected \(ColourFormat.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")), found \"\(v)\"")
            }
        }
        s.hotkey = r.hotkey(s.hotkey, id: hotkeyID)
        return s
    }

    static let defaultsTOML = """
    [colour]
    # The colour picker (Screen Recording, never asked for: add the app in System Settings ›
    # Privacy & Security › Screen & System Audio Recording). Stays off while mac-utils runs.
    format = "hex"                  # what `colour` prints: hex, rgb, hsl or json (the menu and hotkey copy hex)
    hotkey = "ctrl-cmd-p"           # opens the picker (super-p with super = ctrl-cmd); "" for none

    """
}

/// `[suspend]`: keeping the Mac awake, as mac-utils' `[suspend]`, plus `hotkey` (mac-utils'
/// `[hotkeys] suspend`, none by default). It's off at every start, as it was in mac-utils:
/// only the menu, the CLI and the hotkey switch it on.
public struct SuspendSettings: Equatable, Sendable {
    /// Keep the display awake too, not only the system.
    public var preventDisplaySleep = true
    /// Switches it on or off; none by default.
    public var hotkey: KeyCombo?

    public static let hotkeyID = "suspend.hotkey"

    public init() {}

    public static let section = ConfigSection(name: "suspend", module: .utils, defaults: defaultsTOML) { r in
        read(&r)
    }

    static func read(_ r: inout SectionReader) -> SuspendSettings {
        var s = SuspendSettings()
        if let v = r.bool("prevent_display_sleep") { s.preventDisplaySleep = v }
        s.hotkey = r.hotkey(s.hotkey, id: hotkeyID)
        return s
    }

    static let defaultsTOML = """
    [suspend]
    # Sleep suspend: an IOKit power assertion while it's on (`pmset -g assertions` shows it).
    # Off at every start; switched from the menu, `suspend on|off|toggle` or the hotkey.
    prevent_display_sleep = true    # false: the display may sleep, the Mac doesn't
    hotkey = ""                     # switches it, e.g. "super-shift-s"; "" for none

    """
}

extension SectionReader {
    /// `hotkey = "…"` in a utility's section: a combo, or `""` for none. A bad one is a
    /// problem and `current` stays. One that's set is declared, so `config check` finds a
    /// clash with `[keybinds]` or the WM's keys before anything is registered.
    mutating func hotkey(_ current: KeyCombo?, id: String) -> KeyCombo? {
        var combo = current
        if let text = string("hotkey") {
            combo = text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : self.combo(text, key: "hotkey") ?? current
        }
        if let combo { declareBinding(combo, id: id) }
        return combo
    }
}

/// Every section the utilities own, all typed.
enum UtilsSections {
    static var all: [ConfigSection] {
        [ClipboardSettings.section, CapsLockSettings.section, ScrollSettings.section, CleanerSettings.section,
         ColourSettings.section, SuspendSettings.section]
    }
}
