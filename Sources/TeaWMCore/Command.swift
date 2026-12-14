import Foundation

public enum Direction: String, Codable, CaseIterable, Sendable {
    case left, right, up, down
}

/// A window manager action (design 4.1, 5.2). The same strings are used for `[wm.bindings]`
/// values and for `teacup wm …` arguments, so both go through `Command.parse`.
public enum Command: Equatable, Sendable, CustomStringConvertible {
    /// Left and right move between columns; up and down within a stacked column.
    case focus(Direction)
    /// Left and right move the column; up and down move the window within its column.
    case swap(Direction)
    case centre
    case cycleWidth
    case toggleFullWidth
    case fillScreen
    case toggleFloat
    /// Pull the next column's first window into this column.
    case consume
    /// Pop the focused window out of its column into a new one on its right.
    case expel
    case workspace(Int)
    case moveToWorkspace(Int)
    /// Back to the workspace you were on before (`super-backtick`).
    case workspacePrevious
    /// Next and previous by number, for swipes: skip empty ones and stop at the ends by
    /// default (design 4.2).
    case workspaceNext
    case workspacePrev
    case focusWindow(WindowID)
    case toggleSticky
    /// Focus the workspace shown on the next (or previous) display, left to right (design 4.6).
    case focusDisplay(DisplayStep)
    /// Send the focused window to the workspace shown on the next display, and follow it
    /// unless `follow_moved_window` is off.
    case moveToDisplay(DisplayStep)
    /// Show the current workspace on the next display instead, and go with it. Not for a
    /// pinned workspace.
    case moveWorkspaceToDisplay(DisplayStep)

    /// Every command name, in the order `help` lists them.
    public static let names = [
        "focus", "swap", "centre", "cycle-width", "toggle-full-width", "fill-screen",
        "toggle-float", "consume", "expel", "workspace", "move-to-workspace",
        "workspace-previous", "workspace-next", "workspace-prev", "focus-window", "toggle-sticky",
        "focus-display", "move-to-display", "move-workspace-to-display",
    ]

    /// One line per command, for `teacup wm help`.
    public static let usage = [
        "focus left|right|up|down", "swap left|right|up|down", "centre", "cycle-width",
        "toggle-full-width", "fill-screen", "toggle-float", "consume", "expel", "workspace N",
        "move-to-workspace N", "workspace-previous", "workspace-next", "workspace-prev",
        "focus-window ID", "toggle-sticky", "focus-display next|prev", "move-to-display next|prev",
        "move-workspace-to-display next|prev",
    ]

    /// The canonical text, which `parse` reads back.
    public var description: String {
        switch self {
        case .focus(let d): "focus \(d.rawValue)"
        case .swap(let d): "swap \(d.rawValue)"
        case .centre: "centre"
        case .cycleWidth: "cycle-width"
        case .toggleFullWidth: "toggle-full-width"
        case .fillScreen: "fill-screen"
        case .toggleFloat: "toggle-float"
        case .consume: "consume"
        case .expel: "expel"
        case .workspace(let n): "workspace \(n)"
        case .moveToWorkspace(let n): "move-to-workspace \(n)"
        case .workspacePrevious: "workspace-previous"
        case .workspaceNext: "workspace-next"
        case .workspacePrev: "workspace-prev"
        case .focusWindow(let id): "focus-window \(id)"
        case .toggleSticky: "toggle-sticky"
        case .focusDisplay(let d): "focus-display \(d.rawValue)"
        case .moveToDisplay(let d): "move-to-display \(d.rawValue)"
        case .moveWorkspaceToDisplay(let d): "move-workspace-to-display \(d.rawValue)"
        }
    }

    /// Parses a command string such as `"focus left"` or `"workspace 3"`. Words are separated
    /// by whitespace; names are case-sensitive, like the config keys.
    public static func parse(_ text: String) -> Result<Command, CommandError> {
        parse(words: text.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    /// Parses CLI arguments, e.g. `["move-to-workspace", "4"]`.
    public static func parse(words: [String]) -> Result<Command, CommandError> {
        guard let name = words.first else {
            return .failure(CommandError("empty command; expected one of: \(names.joined(separator: ", "))"))
        }
        let args = Array(words.dropFirst())

        func none(_ c: Command) -> Result<Command, CommandError> {
            args.isEmpty ? .success(c)
                : .failure(CommandError("\(name): takes no arguments, found \"\(args.joined(separator: " "))\""))
        }
        func one() -> Result<String, CommandError> {
            switch args.count {
            case 1: .success(args[0])
            case 0: .failure(CommandError("\(name): missing argument; usage: \(usageLine(name))"))
            default: .failure(CommandError("\(name): too many arguments; usage: \(usageLine(name))"))
            }
        }
        func direction(_ make: @escaping (Direction) -> Command) -> Result<Command, CommandError> {
            one().flatMap { a in
                guard let d = Direction(rawValue: a) else {
                    return .failure(CommandError("\(name): expected left, right, up or down, found \"\(a)\""))
                }
                return .success(make(d))
            }
        }
        func display(_ make: @escaping (DisplayStep) -> Command) -> Result<Command, CommandError> {
            one().flatMap { a in
                guard let d = DisplayStep(rawValue: a) else {
                    return .failure(CommandError("\(name): expected next or prev, found \"\(a)\""))
                }
                return .success(make(d))
            }
        }
        func workspace(_ make: @escaping (Int) -> Command) -> Result<Command, CommandError> {
            one().flatMap { a in
                guard let n = Int(a), (1 ... WMCore.workspaceCount).contains(n) else {
                    return .failure(CommandError(
                        "\(name): expected a workspace number from 1 to \(WMCore.workspaceCount), found \"\(a)\""))
                }
                return .success(make(n))
            }
        }

        switch name {
        case "focus": return direction { .focus($0) }
        case "swap": return direction { .swap($0) }
        case "centre": return none(.centre)
        case "cycle-width": return none(.cycleWidth)
        case "toggle-full-width": return none(.toggleFullWidth)
        case "fill-screen": return none(.fillScreen)
        case "toggle-float": return none(.toggleFloat)
        case "consume": return none(.consume)
        case "expel": return none(.expel)
        case "workspace": return workspace { .workspace($0) }
        case "move-to-workspace": return workspace { .moveToWorkspace($0) }
        case "workspace-previous": return none(.workspacePrevious)
        case "workspace-next": return none(.workspaceNext)
        case "workspace-prev": return none(.workspacePrev)
        case "focus-window":
            return one().flatMap { a in
                guard let id = WindowID(a) else {
                    return .failure(CommandError("focus-window: expected a window ID (a whole number), found \"\(a)\""))
                }
                return .success(.focusWindow(id))
            }
        case "toggle-sticky": return none(.toggleSticky)
        case "focus-display": return display { .focusDisplay($0) }
        case "move-to-display": return display { .moveToDisplay($0) }
        case "move-workspace-to-display": return display { .moveWorkspaceToDisplay($0) }
        default:
            var message = "unknown command \"\(name)\""
            if let near = suggestion(for: name) { message += " (did you mean \"\(near)\"?)" }
            return .failure(CommandError(message + "; expected one of: \(names.joined(separator: ", "))"))
        }
    }

    private static func usageLine(_ name: String) -> String {
        usage.first { $0.hasPrefix(name + " ") } ?? name
    }

    /// The closest known name, for typos such as `center` or `workspace-prevous`.
    private static func suggestion(for name: String) -> String? {
        let scored = names.map { ($0, editDistance($0, name)) }.min { $0.1 < $1.1 }
        guard let (best, d) = scored, d <= max(2, name.count / 4) else { return nil }
        return best
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0 ... b.count)
        for i in a.indices {
            var prev = row[0]
            row[0] = i + 1
            for j in b.indices {
                let old = row[j + 1]
                row[j + 1] = min(row[j + 1] + 1, row[j] + 1, prev + (a[i] == b[j] ? 0 : 1))
                prev = old
            }
        }
        return row[b.count]
    }
}

/// A command string that didn't parse. `message` is one line, suitable for `config check`
/// (prefixed with the binding's key) and for the CLI.
public struct CommandError: Error, Equatable, Sendable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// A default `[wm.bindings]` entry: a TeaKit combo string and a command string.
public struct DefaultBinding: Equatable, Sendable {
    public let combo: String
    public let command: String

    public init(_ combo: String, _ command: String) {
        self.combo = combo
        self.command = command
    }
}

public extension Command {
    /// The design 4.1 bindings, all on `super`. `[wm.bindings]` entries replace these by
    /// combo. `toggle-sticky` and `move-workspace-to-display` have no default key.
    static let defaultBindings: [DefaultBinding] = {
        var b: [DefaultBinding] = []
        for (key, dir) in [("h", "left"), ("j", "down"), ("k", "up"), ("l", "right")] {
            b.append(DefaultBinding("super-\(key)", "focus \(dir)"))
        }
        for (key, dir) in [("h", "left"), ("j", "down"), ("k", "up"), ("l", "right")] {
            b.append(DefaultBinding("super-shift-\(key)", "swap \(dir)"))
        }
        b += [
            DefaultBinding("super-m", "centre"),
            DefaultBinding("super-r", "cycle-width"),
            DefaultBinding("super-f", "toggle-full-width"),
            DefaultBinding("super-shift-f", "fill-screen"),
            DefaultBinding("super-v", "toggle-float"),
            DefaultBinding("super-period", "consume"),
            DefaultBinding("super-comma", "expel"),
            DefaultBinding("super-backtick", "workspace-previous"),
            DefaultBinding("super-tab", "focus-display next"),
            DefaultBinding("super-shift-tab", "move-to-display next"),
        ]
        for n in 1 ... WMCore.workspaceCount {
            b.append(DefaultBinding("super-\(n)", "workspace \(n)"))
        }
        for n in 1 ... WMCore.workspaceCount {
            b.append(DefaultBinding("super-shift-\(n)", "move-to-workspace \(n)"))
        }
        return b
    }()
}
