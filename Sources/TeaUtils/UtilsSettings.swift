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

/// `[cleaner]`: the keyboard cleaner, as mac-utils has it.
public struct CleanerSettings: Equatable, Sendable {
    /// Seconds before the keyboard unlocks on its own.
    public var timeout = 60.0
    /// Seconds both ⌘ keys must be held to unlock.
    public var exitHold = 2.0

    public init() {}

    public static let section = ConfigSection(name: "cleaner", module: .utils, defaults: defaultsTOML) { r in
        read(&r)
    }

    static func read(_ r: inout SectionReader) -> CleanerSettings {
        var s = CleanerSettings()
        if let v = r.double("timeout", in: CleanerUnlock.timeoutRange) { s.timeout = v }
        if let v = r.double("exit_hold", in: 0.5 ... 30) { s.exitHold = v }
        return s
    }

    static let defaultsTOML = """
    [cleaner]
    timeout = 60                    # seconds until the keyboard unlocks on its own (5–600)
    exit_hold = 2                   # seconds to hold both ⌘ keys to unlock

    """
}

/// Every section the utilities own: typed for the ones built so far, free-form for the rest.
enum UtilsSections {
    /// Built in later batches of roadmap step 6; anything in them is accepted until then.
    static let later = ["clipboard", "colour", "suspend"]

    static var all: [ConfigSection] {
        [CapsLockSettings.section, ScrollSettings.section, CleanerSettings.section]
            + later.map {
                .freeform($0, module: .utils, note: "Arrives with a later batch of roadmap step 6; anything here is accepted until then.")
            }
    }
}
