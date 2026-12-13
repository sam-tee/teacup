import Foundation

/// Takes the global `--config FILE` (or `--config=FILE`) option off the front of argv, before
/// the command, so it can't clash with a command's own options. The path is made absolute
/// against `cwd`, since the app may be started from another directory. Copied from mac-utils.
public func splitConfigOption(_ argv: [String],
                              cwd: String = FileManager.default.currentDirectoryPath) throws -> (config: URL?, rest: [String]) {
    var rest = argv[...]
    var path: String?
    while let first = rest.first {
        if first == "--config" {
            guard rest.count > 1 else { throw ArgsError(message: "--config needs a file") }
            path = rest[rest.startIndex + 1]
            rest = rest.dropFirst(2)
        } else if first.hasPrefix("--config=") {
            path = String(first.dropFirst("--config=".count))
            rest = rest.dropFirst()
        } else {
            break
        }
        if path?.isEmpty == true { throw ArgsError(message: "--config needs a file") }
    }
    let url = path.map { p in
        URL(fileURLWithPath: NSString(string: p).expandingTildeInPath,
            relativeTo: URL(fileURLWithPath: cwd, isDirectory: true)).standardizedFileURL
    }
    return (url, Array(rest))
}

/// LaunchServices adds `-psn_…` on older systems, and AppKit accepts `-NSFoo value` defaults
/// overrides; neither is a CLI command.
public func dropSystemArguments(_ argv: [String]) -> [String] {
    argv.filter { !$0.hasPrefix("-psn_") && !$0.hasPrefix("-NS") }
}

public struct ArgsError: Error, CustomStringConvertible {
    public let message: String
    public init(message: String) { self.message = message }
    public var description: String { message }
}

public func usageText(for app: AppSpec, commands: [ModuleCommand] = []) -> String {
    func row(_ command: String, _ what: String) -> String {
        "  " + command.padding(toLength: 22, withPad: " ", startingAt: 0) + what
    }
    var lines = [
        "usage: \(app.cliName) [--config FILE] <command>",
        "",
        row("--config FILE", "use FILE instead of ~/.config/teacup/config.toml"),
        "",
        row("status [--json]", "app, modules, Accessibility, config, input tap, warnings"),
        row("reload", "read the config again now (it also reloads on save)"),
        row("quit", "stop the running \(app.name).app"),
    ]
    lines += commands.map { row("\($0.name) …", $0.summary) }
    lines += [
        "",
        row("config check [FILE]", "validate FILE (default: the config); exits 1 on problems"),
        row("config path", "print the config file's path"),
        row("config default", "print the defaults as TOML"),
        row("version | help", ""),
        "",
        "`config` runs here and needs no running app. Everything else talks to the running",
        "\(app.name).app over $XDG_STATE_HOME/\(app.cliName)/ctl.sock",
        "(default ~/.local/state/\(app.cliName)/ctl.sock).",
    ]
    return lines.map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }.joined(separator: "\n")
}
