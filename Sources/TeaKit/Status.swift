import Foundation

/// What `status` reports, as text or (`status --json`) as JSON from the same value.
struct StatusReport: Codable {
    struct App: Codable {
        var name: String
        var version: String
        var bundleID: String
        var path: String
        var pid: Int32
    }

    struct Module: Codable {
        var id: String
        var name: String
        var status: [String]
    }

    struct Config: Codable {
        var path: String
        var state: String
        var exists: Bool
        var lastRead: Date?
        var lastLoaded: Date?
        var keptLastGood: Bool
        var problems: [String]
        var superModifiers: String
    }

    struct Input: Codable {
        var tap: String
        var events: UInt64
        var swallowed: UInt64
        var reenables: UInt64
        var disabledByTimeout: UInt64
        var disabledByUserInput: UInt64
        var slowestCallbackMicroseconds: UInt64
        var lastEventSecondsAgo: UInt64?
        var bindings: Int
        var subscribers: Int
        var gestures: String?
        /// How many `[keybinds]`, and which app runs them (TeaUtils, in the split pair).
        var keybinds: String?
        /// The bindings registered as Carbon hotkeys, which work in password fields.
        var hotkeys: String?
    }

    struct BindingInfo: Codable {
        var id: String
        var combo: String
        var command: String?
    }

    struct Warning: Codable {
        var source: String
        var message: String
    }

    var app: App
    var modules: [Module]
    var accessibility: Bool
    var socket: String
    var config: Config
    var input: Input
    var bindings: [BindingInfo]
    var warnings: [Warning]

    func json() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        return (try? enc.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    func text() -> String {
        var lines: [String] = []
        func row(_ label: String, _ value: String) {
            lines.append((label + ":").padding(toLength: 15, withPad: " ", startingAt: 0) + value)
        }
        row("app", "\(app.name) \(app.version) (\(app.bundleID))")
        row("path", app.path)
        row("pid", "\(app.pid)")
        row("modules", modules.map { "\($0.id) (\($0.name))" }.joined(separator: ", "))
        for m in modules {
            for s in m.status { row(m.id, s) }
        }
        row("accessibility", accessibility ? "yes" : "no")
        row("socket", socket)

        lines.append("")
        row("config", config.path)
        row("  state", config.state)
        row("  super", config.superModifiers)
        for p in config.problems { row("  problem", p) }

        lines.append("")
        row("input", "tap \(input.tap)")
        var counts = "\(input.events) events, \(input.swallowed) swallowed, \(input.reenables) re-enable\(input.reenables == 1 ? "" : "s")"
        if input.reenables > 0 {
            counts += " (\(input.disabledByTimeout) after timeouts, \(input.disabledByUserInput) after user input)"
        }
        row("  counters", counts)
        if input.events > 0 {
            let slow = input.slowestCallbackMicroseconds < 1000
                ? "\(input.slowestCallbackMicroseconds) µs"
                : String(format: "%.1f ms", Double(input.slowestCallbackMicroseconds) / 1000)
            row("  callback", "slowest \(slow)" + (input.lastEventSecondsAgo.map { ", last event \(Self.ago($0)) ago" } ?? ""))
        }
        if let g = input.gestures { row("  gestures", g) }
        row("  bindings", "\(input.bindings)")
        if let h = input.hotkeys { row("  hotkeys", h) }
        if let k = input.keybinds { row("  keybinds", k) }
        row("  subscribers", "\(input.subscribers) (gestures, scrolling and pointer)")
        if !bindings.isEmpty {
            let width = bindings.map(\.combo.count).max() ?? 0
            for b in bindings {
                row("  bind", b.combo.padding(toLength: width + 2, withPad: " ", startingAt: 0) + (b.command ?? b.id))
            }
        }

        if !warnings.isEmpty {
            lines.append("")
            for w in warnings { row("warning", "\(w.message) (\(w.source))") }
        }
        return lines.joined(separator: "\n")
    }

    static func ago(_ s: UInt64) -> String {
        switch s {
        case ..<120: return "\(s) s"
        case ..<7200: return "\(s / 60) min"
        default: return "\(s / 3600) h"
        }
    }
}
