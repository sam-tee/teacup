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

public func usageText(for app: AppSpec) -> String {
    """
    usage: \(app.cliName) [--config FILE] <command>

      --config FILE   use FILE instead of ~/.config/teacup/config.toml
                      (accepted, not read yet: config arrives in roadmap step 2)

      status          app name, modules, Accessibility permission
      quit            stop the running \(app.name).app
      version | help

    \(app.name).app must already be running; the CLI talks to it over
    $XDG_STATE_HOME/\(app.cliName)/ctl.sock (default ~/.local/state/\(app.cliName)/ctl.sock).
    """
}
