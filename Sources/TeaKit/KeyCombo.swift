import Foundation

// Pure: Foundation only, so it is unit-tested and usable from `config check`.

/// A key combination such as `ctrl-cmd-h` or `super-shift-1`, adapted from mac-utils. Key
/// codes are macOS virtual key codes (ANSI layout positions, Carbon's `kVK_*`), so a binding
/// stays on the same physical key whatever the keyboard layout.
public struct KeyCombo: Hashable, Sendable, CustomStringConvertible {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)

        // CGEventFlags' device-independent bits (kCGEventFlagMask*), written out so this file
        // needs no CoreGraphics.
        static let cgShift: UInt64 = 0x0002_0000
        static let cgControl: UInt64 = 0x0004_0000
        static let cgOption: UInt64 = 0x0008_0000
        static let cgCommand: UInt64 = 0x0010_0000

        /// The four modifiers in a CGEventFlags value. Everything else is ignored on purpose:
        /// caps lock (so bindings work with it on), fn and numeric pad (arrow and function
        /// keys carry them, so `super-left` would otherwise never match), help, and the
        /// device-dependent left/right bits.
        public init(eventFlags raw: UInt64) {
            var m: Modifiers = []
            if raw & Self.cgControl != 0 { m.insert(.control) }
            if raw & Self.cgOption != 0 { m.insert(.option) }
            if raw & Self.cgShift != 0 { m.insert(.shift) }
            if raw & Self.cgCommand != 0 { m.insert(.command) }
            self = m
        }

        /// The CGEventFlags bits for these modifiers, for synthetic events.
        public var eventFlags: UInt64 {
            var raw: UInt64 = 0
            if contains(.control) { raw |= Self.cgControl }
            if contains(.option) { raw |= Self.cgOption }
            if contains(.shift) { raw |= Self.cgShift }
            if contains(.command) { raw |= Self.cgCommand }
            return raw
        }

        /// e.g. "⌃⌥⌘", in Apple's order.
        public var display: String {
            var s = ""
            if contains(.control) { s += "⌃" }
            if contains(.option) { s += "⌥" }
            if contains(.shift) { s += "⇧" }
            if contains(.command) { s += "⌘" }
            return s
        }

        /// e.g. "ctrl-alt-cmd", the config spelling.
        public var configName: String {
            var parts: [String] = []
            if contains(.control) { parts.append("ctrl") }
            if contains(.option) { parts.append("alt") }
            if contains(.shift) { parts.append("shift") }
            if contains(.command) { parts.append("cmd") }
            return parts.joined(separator: "-")
        }
    }

    public struct ParseError: Error, Equatable, Sendable, CustomStringConvertible {
        public let message: String
        public var description: String { message }
    }

    public var keyCode: UInt16
    public var modifiers: Modifiers
    /// Canonical key name, lower-case (e.g. "h", "f12", "return", "`").
    public var key: String

    public init(keyCode: UInt16, modifiers: Modifiers, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    /// The default meaning of `super`; `[keys] super` overrides it (design 2.2).
    public static let defaultSuper: Modifiers = [.control, .option, .command]

    /// What the keyboard actually sees: two combos with the same binding key clash, however
    /// they were written ("cmd-ctrl-e", "ctrl-cmd-e", or "super-e" with super = ctrl-cmd).
    public var bindingKey: BindingKey { BindingKey(keyCode: keyCode, modifiers: modifiers) }

    /// Human-readable form, e.g. "⌃⌘H".
    public var display: String {
        modifiers.display + (Self.displayNames[key] ?? key.uppercased())
    }

    public var description: String { display }

    /// Parses an AeroSpace-style combo: modifiers and a key joined by `-`, e.g. `ctrl-cmd-h`,
    /// `super-shift-1`, `super-enter`, `super-backtick`. `super` stands for `superModifiers`
    /// and can sit alongside other modifiers. The minus key is `minus` (or a trailing `--`).
    ///
    /// A global binding needs a modifier unless the key is a function key, or it would take
    /// a letter away from every app; `requireModifier: false` is for keys that are sent
    /// rather than listened for.
    public static func parse(_ text: String, superModifiers: Modifiers = defaultSuper,
                             requireModifier: Bool = true) -> Result<KeyCombo, ParseError> {
        if let e = plusError(text) { return .failure(e) }
        let lower = text.lowercased().trimmingCharacters(in: .whitespaces)
        var parts: [String]
        if lower.hasSuffix("--") {
            parts = lower.dropLast(2).split(separator: "-", omittingEmptySubsequences: false).map(String.init) + ["-"]
        } else {
            parts = lower.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        }
        parts = parts.map { $0.trimmingCharacters(in: .whitespaces) }
        guard let rawKey = parts.last, !rawKey.isEmpty else {
            return .failure(ParseError(message: "'\(text)': no key"))
        }
        var mods: Modifiers = []
        for p in parts.dropLast() {
            if p == "super" {
                mods.formUnion(superModifiers)
            } else if let m = modifier(p) {
                mods.insert(m)
            } else {
                return .failure(ParseError(message: p.isEmpty
                        ? "'\(text)': empty modifier (write the minus key as 'minus')"
                        : "'\(text)': unknown modifier '\(p)'"))
            }
        }
        if modifier(rawKey) != nil || rawKey == "super" {
            return .failure(ParseError(message: "'\(text)': ends in a modifier, not a key"))
        }
        let keyName = keyAliases[rawKey] ?? rawKey
        guard let code = keyCodes[keyName] else {
            return .failure(ParseError(message: "'\(text)': unknown key '\(rawKey)'"))
        }
        if requireModifier && mods.isEmpty && !isFunctionKey(keyName) {
            return .failure(ParseError(message: "'\(text)' needs at least one modifier"))
        }
        return .success(KeyCombo(keyCode: code, modifiers: mods, key: keyName))
    }

    /// Parses a bare modifier set such as `ctrl-alt-cmd`, as `[keys] super` is written.
    /// `super` itself isn't allowed in it: it would refer to itself.
    public static func parseModifiers(_ text: String) -> Result<Modifiers, ParseError> {
        if let e = plusError(text) { return .failure(e) }
        var mods: Modifiers = []
        let parts = text.lowercased().split(separator: "-", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        for p in parts where !(p.isEmpty && parts.count == 1) {
            if p == "super" { return .failure(ParseError(message: "'\(text)': super can't be defined in terms of itself")) }
            guard let m = modifier(p) else {
                return .failure(ParseError(message: "'\(text)': unknown modifier '\(p)' (expected ctrl, alt, shift or cmd)"))
            }
            mods.insert(m)
        }
        if mods.isEmpty { return .failure(ParseError(message: "'\(text)': needs at least one modifier")) }
        return .success(mods)
    }

    /// A modifier set that may use `super`, as a setting that *sends* modifiers is written
    /// (`[caps_lock] hold = "super"`): `super`, `super-shift` or `ctrl-alt-cmd`.
    public static func parseModifiers(_ text: String, superModifiers: Modifiers) -> Result<Modifiers, ParseError> {
        if let e = plusError(text) { return .failure(e) }
        var mods: Modifiers = []
        let parts = text.lowercased().split(separator: "-", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        for p in parts where !(p.isEmpty && parts.count == 1) {
            if p == "super" {
                mods.formUnion(superModifiers)
            } else if let m = modifier(p) {
                mods.insert(m)
            } else {
                return .failure(ParseError(message: "'\(text)': unknown modifier '\(p)' (expected super, ctrl, alt, shift or cmd)"))
            }
        }
        if mods.isEmpty { return .failure(ParseError(message: "'\(text)': needs at least one modifier")) }
        return .success(mods)
    }

    static func isFunctionKey(_ name: String) -> Bool {
        name.hasPrefix("f") && name.count > 1 && Int(name.dropFirst()) != nil
    }

    /// The old "ctrl+cmd+v" spelling, with the AeroSpace-style one to use instead.
    private static func plusError(_ text: String) -> ParseError? {
        let lower = text.lowercased().trimmingCharacters(in: .whitespaces)
        guard lower.contains("+"), lower != "+" else { return nil }
        let suggestion = lower.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "+", with: "-")
        return ParseError(message: "'\(text)': join keys with '-', e.g. '\(suggestion)'")
    }

    private static func modifier(_ name: String) -> Modifiers? {
        switch name {
        case "cmd", "command", "⌘": .command
        case "ctrl", "control", "⌃": .control
        case "alt", "opt", "option", "⌥": .option
        case "shift", "⇧": .shift
        default: nil
        }
    }

    /// AeroSpace key names (lower-cased, since parsing is case-insensitive) mapped to the
    /// canonical names below.
    static let keyAliases: [String: String] = [
        "enter": "return", "esc": "escape", "backspace": "delete", "forwarddelete": "forwarddelete",
        "minus": "-", "equal": "=", "comma": ",", "period": ".", "slash": "/", "backslash": "\\",
        "semicolon": ";", "quote": "'", "backtick": "`", "grave": "`",
        "leftsquarebracket": "[", "rightsquarebracket": "]",
        "sectionsign": "§",
        "keypaddecimalmark": "keypad.", "keypadmultiply": "keypad*", "keypadplus": "keypad+",
        "keypaddivide": "keypad/", "keypadminus": "keypad-", "keypadequal": "keypad=",
    ]

    static let displayNames: [String: String] = [
        "space": "Space", "return": "↩", "tab": "⇥", "escape": "⎋", "delete": "⌫", "forwarddelete": "⌦",
        "left": "←", "right": "→", "up": "↑", "down": "↓",
        "home": "↖", "end": "↘", "pageup": "⇞", "pagedown": "⇟",
    ]

    static let keyCodes: [String: UInt16] = {
        var m: [String: UInt16] = [
            "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07,
            "c": 0x08, "v": 0x09, "§": 0x0A, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F,
            "y": 0x10, "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17,
            "=": 0x18, "9": 0x19, "7": 0x1A, "-": 0x1B, "8": 0x1C, "0": 0x1D, "]": 0x1E, "o": 0x1F,
            "u": 0x20, "[": 0x21, "i": 0x22, "p": 0x23, "l": 0x25, "j": 0x26, "'": 0x27, "k": 0x28,
            ";": 0x29, "\\": 0x2A, ",": 0x2B, "/": 0x2C, "n": 0x2D, "m": 0x2E, ".": 0x2F, "`": 0x32,
            "return": 0x24, "tab": 0x30, "space": 0x31, "delete": 0x33, "escape": 0x35,
            "home": 0x73, "pageup": 0x74, "forwarddelete": 0x75, "end": 0x77, "pagedown": 0x79,
            "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
            "keypad.": 0x41, "keypad*": 0x43, "keypad+": 0x45, "keypadclear": 0x47, "keypad/": 0x4B,
            "keypadenter": 0x4C, "keypad-": 0x4E, "keypad=": 0x51,
        ]
        let keypadDigits: [UInt16] = [0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5B, 0x5C]
        for (i, code) in keypadDigits.enumerated() { m["keypad\(i)"] = code }
        let fkeys: [UInt16] = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F,
                               0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A]
        for (i, code) in fkeys.enumerated() { m["f\(i + 1)"] = code }
        return m
    }()
}

/// What a binding is looked up by: the key and its normalised modifiers.
public struct BindingKey: Hashable, Sendable {
    public let keyCode: UInt16
    public let modifiers: KeyCombo.Modifiers

    public init(keyCode: UInt16, modifiers: KeyCombo.Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// From a key event's keycode and raw CGEventFlags.
    public init(keyCode: UInt16, eventFlags: UInt64) {
        self.init(keyCode: keyCode, modifiers: KeyCombo.Modifiers(eventFlags: eventFlags))
    }
}
