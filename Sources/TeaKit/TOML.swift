import Foundation

// Pure: Foundation only, so `config check` and the tests run without AppKit.

/// A small TOML subset parser, adapted from mac-utils: tables, arrays of tables, dotted keys,
/// basic and literal strings (multi-line too), integers, floats, booleans, arrays and inline
/// tables. Enough for a config file. Dates are refused with a clear error rather than misread.
public enum TOMLValue: Equatable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([TOMLValue])
    case table([String: TOMLValue])

    public var typeName: String {
        switch self {
        case .string: "string"
        case .int: "integer"
        case .double: "float"
        case .bool: "boolean"
        case .array: "array"
        case .table: "table"
        }
    }
}

public struct TOMLError: Error, CustomStringConvertible, Equatable, Sendable {
    public let line: Int
    public let message: String
    public var description: String { "line \(line): \(message)" }
}

public enum TOML {
    public static func parse(_ text: String) throws -> [String: TOMLValue] {
        var parser = Parser(scalars: Array(text.unicodeScalars))
        return try parser.parseDocument()
    }

    /// A key as it would be written in TOML: bare if it can be, quoted otherwise. Used to name
    /// keys in problems, e.g. `keybinds.super-enter` or `keybinds."a b"`.
    public static func key(_ k: String) -> String {
        let bare = !k.isEmpty && k.unicodeScalars.allSatisfy { c in
            ("a"..."z").contains(c) || ("A"..."Z").contains(c) || ("0"..."9").contains(c) || c == "_" || c == "-"
        }
        if bare { return k }
        return "\"" + k.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

private struct Parser {
    let scalars: [Unicode.Scalar]
    var i = 0
    var line = 1
    var root: [String: TOMLValue] = [:]
    var currentTable: [String] = []

    init(scalars: [Unicode.Scalar]) { self.scalars = scalars }

    var atEnd: Bool { i >= scalars.count }
    var peek: Unicode.Scalar? { atEnd ? nil : scalars[i] }

    func error(_ message: String) -> TOMLError { TOMLError(line: line, message: message) }

    mutating func advance() {
        if scalars[i] == "\n" { line += 1 }
        i += 1
    }

    mutating func skipSpaces() {
        while let c = peek, c == " " || c == "\t" { advance() }
    }

    mutating func skipComment() {
        if peek == "#" { while let c = peek, c != "\n" { advance() } }
    }

    /// Whitespace, newlines and comments (used between statements and inside arrays).
    mutating func skipTrivia() {
        while let c = peek {
            if c == " " || c == "\t" || c == "\n" || c == "\r" { advance() }
            else if c == "#" { skipComment() }
            else { break }
        }
    }

    mutating func expect(_ c: Unicode.Scalar) throws {
        guard peek == c else { throw error("expected '\(c)'") }
        advance()
    }

    mutating func expectLineEnd() throws {
        skipSpaces()
        skipComment()
        if peek == "\r" { advance() }
        guard atEnd || peek == "\n" else { throw error("unexpected content after value") }
    }

    mutating func parseDocument() throws -> [String: TOMLValue] {
        while true {
            skipTrivia()
            guard let c = peek else { break }
            if c == "[" {
                advance()
                // `[[wm.rules]]`: nix's TOML generator writes a list of attrsets this way, so
                // without it one rule would make the whole file a syntax error.
                let arrayOfTables = peek == "["
                if arrayOfTables { advance() }
                skipSpaces()
                let path = try parseKeyPath()
                skipSpaces()
                try expect("]")
                if arrayOfTables { try expect("]") }
                currentTable = path
                if arrayOfTables {
                    try appendTable(path, in: &root, at: path[...])
                } else {
                    try ensureTable(path, in: &root, at: path[...])
                }
            } else {
                let path = try parseKeyPath()
                skipSpaces()
                try expect("=")
                skipSpaces()
                let value = try parseValue()
                try insert(value, at: (currentTable + path)[...], into: &root)
            }
            try expectLineEnd()
        }
        return root
    }

    mutating func parseKeyPath() throws -> [String] {
        var parts = [try parseKey()]
        skipSpaces()
        while peek == "." {
            advance()
            skipSpaces()
            parts.append(try parseKey())
            skipSpaces()
        }
        return parts
    }

    mutating func parseKey() throws -> String {
        if peek == "\"" { return try parseBasicString() }
        if peek == "'" { return try parseLiteralString() }
        var key = ""
        while let c = peek, c.properties.isAlphabetic || ("0"..."9").contains(c) || c == "_" || c == "-" {
            key.unicodeScalars.append(c)
            advance()
        }
        guard !key.isEmpty else { throw error("expected a key") }
        return key
    }

    mutating func parseValue() throws -> TOMLValue {
        guard let c = peek else { throw error("expected a value") }
        switch c {
        case "\"": return .string(try parseBasicString())
        case "'": return .string(try parseLiteralString())
        case "[": return try parseArray()
        case "{": return try parseInlineTable()
        case "t", "f": return try parseBool()
        default: return try parseNumber()
        }
    }

    /// At `"""` or `'''`: the start or end of a multi-line string.
    func atTriple(_ q: Unicode.Scalar) -> Bool {
        i + 2 < scalars.count && scalars[i] == q && scalars[i + 1] == q && scalars[i + 2] == q
    }

    /// After the opening quotes of a multi-line string, a newline straight away is dropped.
    mutating func skipFirstNewline() {
        if peek == "\r", i + 1 < scalars.count, scalars[i + 1] == "\n" { advance() }
        if peek == "\n" { advance() }
    }

    /// At the closing `"""` (or `'''`), up to two more quotes just before it belong to the
    /// string: `""""` ends with one quote of content.
    mutating func closeTriple(_ q: Unicode.Scalar, _ out: inout String) {
        var extra = 0
        while extra < 2, i + 3 < scalars.count, scalars[i + 3] == q { advance(); extra += 1 }
        for _ in 0..<extra { out.unicodeScalars.append(q) }
        advance(); advance(); advance()
    }

    /// Basic strings; `"""multi-line"""` ones too, as nix's TOML generator writes any string
    /// with a newline in it (an indented `''…''` keybind command, say).
    mutating func parseBasicString() throws -> String {
        let multiLine = atTriple("\"")
        if multiLine {
            advance(); advance(); advance()
            skipFirstNewline()
        } else {
            try expect("\"")
        }
        var out = ""
        while true {
            guard let c = peek else { throw error("unterminated string") }
            if multiLine, atTriple("\"") {
                closeTriple("\"", &out)
                return out
            }
            if c == "\n" && !multiLine { throw error("newline in string") }
            advance()
            if c == "\"" && !multiLine { return out }
            if c == "\\" {
                guard let e = peek else { throw error("unterminated escape") }
                // Line-ending backslash: drop it and all whitespace up to the next text.
                if multiLine, e == " " || e == "\t" || e == "\n" || e == "\r" {
                    var j = i
                    while j < scalars.count, scalars[j] == " " || scalars[j] == "\t" { j += 1 }
                    guard j < scalars.count, scalars[j] == "\n" || scalars[j] == "\r" else {
                        throw error("unknown escape \\\(e)")
                    }
                    while let w = peek, w == " " || w == "\t" || w == "\n" || w == "\r" { advance() }
                    continue
                }
                advance()
                switch e {
                case "\"": out += "\""
                case "\\": out += "\\"
                case "n": out += "\n"
                case "t": out += "\t"
                case "r": out += "\r"
                case "b": out += "\u{08}"
                case "f": out += "\u{0C}"
                case "e": out += "\u{1B}"
                case "u", "U":
                    let len = e == "u" ? 4 : 8
                    var hex = ""
                    for _ in 0..<len {
                        guard let h = peek else { throw error("bad unicode escape") }
                        hex.unicodeScalars.append(h)
                        advance()
                    }
                    guard let v = UInt32(hex, radix: 16), let s = Unicode.Scalar(v) else {
                        throw error("bad unicode escape")
                    }
                    out.unicodeScalars.append(s)
                default: throw error("unknown escape \\\(e)")
                }
            } else {
                out.unicodeScalars.append(c)
            }
        }
    }

    mutating func parseLiteralString() throws -> String {
        let multiLine = atTriple("'")
        if multiLine {
            advance(); advance(); advance()
            skipFirstNewline()
        } else {
            try expect("'")
        }
        var out = ""
        while true {
            guard let c = peek else { throw error("unterminated string") }
            if multiLine, atTriple("'") {
                closeTriple("'", &out)
                return out
            }
            if c == "\n" && !multiLine { throw error("newline in string") }
            advance()
            if c == "'" && !multiLine { return out }
            out.unicodeScalars.append(c)
        }
    }

    mutating func parseBool() throws -> TOMLValue {
        for (word, value) in [("true", true), ("false", false)] {
            let w = Array(word.unicodeScalars)
            if i + w.count <= scalars.count, Array(scalars[i..<(i + w.count)]) == w {
                i += w.count
                return .bool(value)
            }
        }
        throw error("expected a value")
    }

    mutating func parseNumber() throws -> TOMLValue {
        var raw = ""
        while let c = peek, ("0"..."9").contains(c) || "+-._eE".unicodeScalars.contains(c) {
            raw.unicodeScalars.append(c)
            advance()
        }
        let cleaned = raw.replacingOccurrences(of: "_", with: "")
        if let v = Int(cleaned) { return .int(v) }
        if cleaned.contains(where: { $0 == "." || $0 == "e" || $0 == "E" }), let v = Double(cleaned) {
            return .double(v)
        }
        throw error(raw.isEmpty ? "expected a value" : "invalid number '\(raw)'")
    }

    mutating func parseArray() throws -> TOMLValue {
        try expect("[")
        var values: [TOMLValue] = []
        while true {
            skipTrivia()
            if peek == "]" { advance(); return .array(values) }
            values.append(try parseValue())
            skipTrivia()
            if peek == "," { advance(); continue }
            skipTrivia()
            try expect("]")
            return .array(values)
        }
    }

    mutating func parseInlineTable() throws -> TOMLValue {
        try expect("{")
        var table: [String: TOMLValue] = [:]
        skipSpaces()
        if peek == "}" { advance(); return .table(table) }
        while true {
            skipSpaces()
            let path = try parseKeyPath()
            skipSpaces()
            try expect("=")
            skipSpaces()
            let value = try parseValue()
            try insert(value, at: path[...], into: &table)
            skipSpaces()
            if peek == "," { advance(); continue }
            try expect("}")
            return .table(table)
        }
    }

    /// Runs `body` on the table at `dict[key]`, creating it if missing. An array of tables
    /// stands for its last element, as TOML says: keys after `[[wm.rules]]` go into the rule
    /// that header just started.
    func withTable(_ key: String, in dict: inout [String: TOMLValue], named full: String,
                   _ body: (inout [String: TOMLValue]) throws -> Void) throws {
        switch dict[key] {
        case nil:
            var sub: [String: TOMLValue] = [:]
            try body(&sub)
            dict[key] = .table(sub)
        case .table(var sub):
            try body(&sub)
            dict[key] = .table(sub)
        case .array(var items):
            guard case .table(var sub)? = items.last else { throw error("'\(full)' is not a table") }
            try body(&sub)
            items[items.count - 1] = .table(sub)
            dict[key] = .array(items)
        default:
            throw error("'\(full)' is already defined as a value")
        }
    }

    func insert(_ value: TOMLValue, at path: ArraySlice<String>, into dict: inout [String: TOMLValue]) throws {
        let key = path.first!
        if path.count == 1 {
            if dict[key] != nil { throw error("duplicate key '\(key)'") }
            dict[key] = value
            return
        }
        try withTable(key, in: &dict, named: key) { sub in
            try insert(value, at: path.dropFirst(), into: &sub)
        }
    }

    func ensureTable(_ full: [String], in dict: inout [String: TOMLValue], at path: ArraySlice<String>) throws {
        guard let key = path.first else { return }
        try withTable(key, in: &dict, named: full.joined(separator: ".")) { sub in
            try ensureTable(full, in: &sub, at: path.dropFirst())
        }
    }

    func appendTable(_ full: [String], in dict: inout [String: TOMLValue], at path: ArraySlice<String>) throws {
        let key = path.first!
        if path.count > 1 {
            return try withTable(key, in: &dict, named: full.joined(separator: ".")) { sub in
                try appendTable(full, in: &sub, at: path.dropFirst())
            }
        }
        switch dict[key] {
        case nil:
            dict[key] = .array([.table([:])])
        case .array(let items) where items.allSatisfy({ if case .table = $0 { true } else { false } }):
            dict[key] = .array(items + [.table([:])])
        default:
            throw error("'\(full.joined(separator: "."))' is already defined and is not an array of tables")
        }
    }
}
