import Foundation

// Pure: Foundation only. `config check` runs this inside the nix build, with no app, no
// AppKit and no real home directory.

/// A config section a module owns (design 2.2): its name, its defaults, and how to read and
/// validate it. TeaKit owns `[keys]` and `[keybinds]`; every other section belongs to a module.
public struct ConfigSection: Sendable {
    /// Top-level table name, e.g. `wm` or `clipboard`. Subtables (`[wm.swipe]`) belong to it.
    public let name: String
    /// Who owns it; nil for TeaKit's own sections.
    public let module: ModuleID?
    /// Commented TOML, header included, printed by `config default`. Must read back with no
    /// problems (a test checks TeaKit's; each module should test its own).
    public let defaults: String
    /// Reads the section (an empty one if the file has none) and returns its typed value,
    /// which modules get back through `TeaConfig.section(_:as:)`. Problems and bindings are
    /// recorded on the reader; keys it never looks at are reported as unknown.
    public let read: @Sendable (inout SectionReader) -> any Sendable

    public init(name: String, module: ModuleID?, defaults: String,
                read: @escaping @Sendable (inout SectionReader) -> any Sendable) {
        self.name = name
        self.module = module
        self.defaults = defaults
        self.read = read
    }

    /// A section that accepts any keys, for modules whose settings don't exist yet. Its raw
    /// table is kept as the typed value.
    public static func freeform(_ name: String, module: ModuleID, note: String) -> ConfigSection {
        ConfigSection(name: name, module: module, defaults: "[\(name)]\n# \(note)\n") { r in
            r.acceptAll()
            return r.rawValues
        }
    }
}

/// One `[keybinds]` entry: a combo that runs a shell command.
public struct Keybind: Equatable, Sendable {
    /// As written in the config, e.g. `super-enter`.
    public let name: String
    public let combo: KeyCombo
    public let command: String

    public init(name: String, combo: KeyCombo, command: String) {
        self.name = name
        self.combo = combo
        self.command = command
    }

    /// Its id in problems and the binding table.
    public var id: String { "keybinds.\(TOML.key(name))" }
}

/// A parsed config: TeaKit's own settings, plus each module's typed section.
public struct TeaConfig: Sendable {
    /// `[keys] super`.
    public var superModifiers: KeyCombo.Modifiers = KeyCombo.defaultSuper
    /// `[keybinds]`, sorted by name.
    public var keybinds: [Keybind] = []
    /// Each module section's value from `ConfigSection.read`, by section name.
    public var sections: [String: any Sendable] = [:]

    public init() {}

    /// The typed value a module's section read returned, e.g.
    /// `config.section("wm", as: WMSettings.self)`.
    public func section<T>(_ name: String, as type: T.Type = T.self) -> T? {
        sections[name] as? T
    }
}

/// What came of reading a config file.
public struct ConfigResult: Sendable {
    /// Everything that was valid, with defaults where something wasn't. Nil after a syntax
    /// error, when nothing in the file can be trusted.
    public let config: TeaConfig?
    /// Empty if the file is fine. Each is one line, starting with the key it's about.
    public let problems: [String]

    public var isValid: Bool { config != nil && problems.isEmpty }
}

/// All the sections one app understands: TeaKit's plus those of the modules it contains.
/// Sections of modules it doesn't contain are skipped silently, so the three apps can share
/// one file (design 2.4); anything else is a problem.
public struct ConfigSchema: Sendable {
    public let modules: Set<ModuleID>
    public let sections: [ConfigSection]

    public init(modules: Set<ModuleID>, sections: [ConfigSection]) {
        self.modules = modules
        self.sections = sections
    }

    static let kitSectionNames: Set<String> = ["keys", "keybinds"]

    static let kitDefaults = """
    [keys]
    # What `super` stands for in every key binding: any of ctrl, alt (or opt), shift and cmd.
    super = "\(KeyCombo.defaultSuper.configName)"

    [keybinds]
    # Shell commands, run with /bin/sh -c and not waited for; their output goes to the log.
    # Combos are AeroSpace-style. Use 'single quotes' for commands with double quotes in.
    # super-enter = "open -a Ghostty"
    # super-shift-b = 'open -na "Helium" --args --new-window'

    """

    /// `config default`: TeaKit's sections, then each module's.
    public var defaultTOML: String {
        ([Self.kitDefaults] + sections.map(\.defaults)).joined(separator: "\n")
    }

    /// Parses and validates a whole file. Never throws: a syntax error is a problem too.
    public func parse(_ text: String) -> ConfigResult {
        let doc: [String: TOMLValue]
        do {
            doc = try TOML.parse(text)
        } catch {
            return ConfigResult(config: nil, problems: ["\(error)"])
        }
        var config = TeaConfig()
        var problems: [String] = []
        var declared: [(id: String, combo: KeyCombo)] = []

        func reader(_ name: String) -> SectionReader? {
            switch doc[name] {
            case nil:
                return SectionReader(path: name, values: [:], superModifiers: config.superModifiers)
            case .table(let t):
                return SectionReader(path: name, values: t, superModifiers: config.superModifiers)
            case let other?:
                problems.append("\(name): should be a table ([\(name)]), found \(other.typeName)")
                return nil
            }
        }
        func finish(_ r: SectionReader) {
            problems += r.finish()
            declared += r.declaredBindings
        }

        // [keys] first: every combo after it depends on what `super` means.
        if var r = reader("keys") {
            if let text = r.string("super") {
                switch KeyCombo.parseModifiers(text) {
                case .success(let mods): config.superModifiers = mods
                case .failure(let e): r.problem("super", e.message)
                }
            }
            finish(r)
        }
        if var r = reader("keybinds") {
            r.superModifiers = config.superModifiers
            for (name, value) in r.entries() {
                guard case .string(let command) = value else {
                    r.problem(name, "expected a command string, found \(value.typeName)")
                    continue
                }
                guard !command.trimmingCharacters(in: .whitespaces).isEmpty else {
                    r.problem(name, "empty command")
                    continue
                }
                guard let combo = r.combo(name, key: name) else { continue }
                let bind = Keybind(name: name, combo: combo, command: command)
                config.keybinds.append(bind)
                r.declareBinding(combo, id: bind.id)
            }
            finish(r)
        }

        for section in sections {
            guard var r = reader(section.name) else { continue }
            r.superModifiers = config.superModifiers
            config.sections[section.name] = section.read(&r)
            finish(r)
        }

        let known = Self.kitSectionNames.union(sections.map(\.name))
        for (name, value) in doc.sorted(by: { $0.key < $1.key }) where !known.contains(name) {
            // Another app's module: that app reads it. Not ours to judge.
            if let owner = ModuleID.owning(section: name), !modules.contains(owner) { continue }
            if case .table = value {
                problems.append("[\(TOML.key(name))]: unknown section")
            } else {
                problems.append("\(TOML.key(name)): unknown key (top-level keys go in a section)")
            }
        }

        // Two bindings on the same keys, in one section or across modules: the keyboard can
        // only send one of them.
        var owners: [BindingKey: String] = [:]
        for (id, combo) in declared {
            if let other = owners[combo.bindingKey] {
                problems.append("\(id): \(combo.display) is already bound by \(other)")
            } else {
                owners[combo.bindingKey] = id
            }
        }
        return ConfigResult(config: config, problems: problems)
    }

    /// The config an empty file gives.
    public var defaults: TeaConfig { parse("").config ?? TeaConfig() }
}

/// Reads one section (or subtable), remembering which keys were looked at so the rest can be
/// reported as unknown. Adapted from mac-utils' Reader: a wrong type or value is a problem
/// and the default is kept.
public struct SectionReader: Sendable {
    /// Dotted path, e.g. `wm.swipe`.
    public let path: String
    public let rawValues: [String: TOMLValue]
    /// What `super` means in combos read from this section.
    public var superModifiers: KeyCombo.Modifiers
    private var used: Set<String> = []
    private var acceptsAll = false
    private(set) var problems: [String] = []
    private(set) var declaredBindings: [(id: String, combo: KeyCombo)] = []

    public init(path: String, values: [String: TOMLValue], superModifiers: KeyCombo.Modifiers) {
        self.path = path
        self.rawValues = values
        self.superModifiers = superModifiers
    }

    /// The full name of a key in this section, for messages.
    public func name(_ key: String) -> String { "\(path).\(TOML.key(key))" }

    public mutating func problem(_ key: String, _ message: String) {
        problems.append("\(name(key)): \(message)")
    }

    /// Every key and value, sorted by key, all counted as read.
    public mutating func entries() -> [(String, TOMLValue)] {
        used.formUnion(rawValues.keys)
        return rawValues.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    /// No key is unknown here.
    public mutating func acceptAll() { acceptsAll = true }

    public mutating func value(_ key: String) -> TOMLValue? {
        used.insert(key)
        return rawValues[key]
    }

    private mutating func mismatch(_ key: String, _ expected: String, _ got: TOMLValue) {
        problem(key, "expected \(expected), found \(got.typeName)")
    }

    public mutating func string(_ key: String) -> String? {
        guard let v = value(key) else { return nil }
        if case .string(let s) = v { return s }
        mismatch(key, "a string", v)
        return nil
    }

    public mutating func bool(_ key: String) -> Bool? {
        guard let v = value(key) else { return nil }
        if case .bool(let b) = v { return b }
        mismatch(key, "true or false", v)
        return nil
    }

    public mutating func int(_ key: String, in range: ClosedRange<Int>? = nil) -> Int? {
        guard let v = value(key) else { return nil }
        guard case .int(let n) = v else { mismatch(key, "an integer", v); return nil }
        if let range, !range.contains(n) {
            problem(key, "must be between \(range.lowerBound) and \(range.upperBound)")
            return nil
        }
        return n
    }

    public mutating func double(_ key: String, in range: ClosedRange<Double>? = nil) -> Double? {
        guard let v = value(key) else { return nil }
        let d: Double
        switch v {
        case .double(let x): d = x
        case .int(let n): d = Double(n)
        default: mismatch(key, "a number", v); return nil
        }
        if let range, !range.contains(d) {
            problem(key, "must be between \(range.lowerBound) and \(range.upperBound)")
            return nil
        }
        return d
    }

    public mutating func strings(_ key: String) -> [String]? {
        guard let v = value(key) else { return nil }
        guard case .array(let items) = v else { mismatch(key, "an array of strings", v); return nil }
        var out: [String] = []
        for item in items {
            guard case .string(let s) = item else { mismatch(key, "an array of strings", item); return nil }
            out.append(s)
        }
        return out
    }

    /// Parses `text` as a combo using this section's `super`; a bad one is a problem on `key`.
    public mutating func combo(_ text: String, key: String, requireModifier: Bool = true) -> KeyCombo? {
        switch KeyCombo.parse(text, superModifiers: superModifiers, requireModifier: requireModifier) {
        case .success(let c): return c
        case .failure(let e):
            problem(key, e.message)
            return nil
        }
    }

    /// A string value that is a combo, e.g. `hold = "super"` style settings use `combo(_:key:)`
    /// directly; this is for `key = "ctrl-cmd-h"`.
    public mutating func comboValue(_ key: String, requireModifier: Bool = true) -> KeyCombo? {
        guard let s = string(key) else { return nil }
        return combo(s, key: key, requireModifier: requireModifier)
    }

    /// A string value that is a set of modifiers to send, e.g. `hold = "super"`. `super` means
    /// this section's `super`.
    public mutating func modifiersValue(_ key: String) -> KeyCombo.Modifiers? {
        guard let s = string(key) else { return nil }
        switch KeyCombo.parseModifiers(s, superModifiers: superModifiers) {
        case .success(let m): return m
        case .failure(let e):
            problem(key, e.message)
            return nil
        }
    }

    /// Records that this config binds `combo`, so clashes with other sections and modules are
    /// found by `config check`, before anything is registered.
    public mutating func declareBinding(_ combo: KeyCombo, id: String) {
        declaredBindings.append((id, combo))
    }

    /// Reads a subtable such as `[wm.swipe]`; its unknown keys are reported under its own path.
    /// `body` runs on an empty table if it's missing.
    public mutating func table<T>(_ key: String, _ body: (inout SectionReader) -> T) -> T? {
        let v = value(key) ?? .table([:])
        guard case .table(let t) = v else { mismatch(key, "a table", v); return nil }
        var sub = SectionReader(path: name(key), values: t, superModifiers: superModifiers)
        let result = body(&sub)
        problems += sub.finish()
        declaredBindings += sub.declaredBindings
        return result
    }

    /// Reads an array of tables such as `[[wm.rules]]`, one `body` call per table, each with its
    /// own reader whose path is `wm.rules[i]` (0-based), so its problems and unknown keys say
    /// which entry they're in. Nil if the key is missing or isn't an array of tables (that's a
    /// problem too).
    public mutating func tables<T>(_ key: String, _ body: (Int, inout SectionReader) -> T) -> [T]? {
        guard let v = value(key) else { return nil }
        guard case .array(let items) = v else { mismatch(key, "an array of tables ([[\(name(key))]])", v); return nil }
        var out: [T] = []
        for (i, item) in items.enumerated() {
            guard case .table(let t) = item else {
                problems.append("\(name(key))[\(i)]: expected a table, found \(item.typeName)")
                continue
            }
            var sub = SectionReader(path: "\(name(key))[\(i)]", values: t, superModifiers: superModifiers)
            out.append(body(i, &sub))
            problems += sub.finish()
            declaredBindings += sub.declaredBindings
        }
        return out
    }

    /// The problems, plus one for each key nobody read.
    func finish() -> [String] {
        guard !acceptsAll else { return problems }
        let unknown = rawValues.keys.filter { !used.contains($0) }.sorted().map { "\(name($0)): unknown key" }
        return problems + unknown
    }
}
