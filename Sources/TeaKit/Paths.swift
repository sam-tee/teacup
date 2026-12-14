import Foundation

/// XDG base directories (with the spec's defaults) rather than ~/Library, so it's all
/// where a dotfiles setup expects it.
/// The config file is shared by all three apps (design 2.4); state is per app.
public enum Paths {
    public static let xdgVariables = ["XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME"]

    /// Directory name under the XDG config base. Shared, so `[keys] super` is set once even
    /// when the split apps run side by side.
    public static let configName = "teacup"

    public static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// `$name` if it's an absolute path (the spec says to ignore relative ones), else `~/fallback`.
    public static func xdgBase(_ name: String, default fallback: String,
                               env: [String: String] = ProcessInfo.processInfo.environment,
                               home: URL = Paths.home) -> URL {
        if let v = env[name], v.hasPrefix("/") { return URL(fileURLWithPath: v, isDirectory: true) }
        return home.appending(path: fallback, directoryHint: .isDirectory)
    }

    public static func stateDir(for app: AppSpec, env: [String: String] = ProcessInfo.processInfo.environment,
                                home: URL = Paths.home) -> URL {
        xdgBase("XDG_STATE_HOME", default: ".local/state", env: env, home: home)
            .appending(path: app.cliName, directoryHint: .isDirectory)
    }

    /// `$XDG_DATA_HOME/teacup`: data that should outlive a crash or a switch between the
    /// apps, such as the clipboard history. Shared by all three, like the config: only one app
    /// at a time may run a given module (design 2.4), so a switch from TeaUtils.app to
    /// Teacup.app keeps the history. Not created here; whoever writes there first does,
    /// owner-only.
    public static func dataDir(env: [String: String] = ProcessInfo.processInfo.environment,
                               home: URL = Paths.home) -> URL {
        xdgBase("XDG_DATA_HOME", default: ".local/share", env: env, home: home)
            .appending(path: configName, directoryHint: .isDirectory)
    }

    public static func socket(for app: AppSpec, env: [String: String] = ProcessInfo.processInfo.environment,
                              home: URL = Paths.home) -> URL {
        stateDir(for: app, env: env, home: home).appending(path: "ctl.sock")
    }

    public static var configFile: URL {
        configOverride ?? xdgBase("XDG_CONFIG_HOME", default: ".config")
            .appending(path: configName, directoryHint: .isDirectory).appending(path: "config.toml")
    }

    /// Set once at startup from the global `--config FILE` option, for the app (the dev run
    /// passes dev-config.toml) and for the CLI's `config check` and `config path`.
    nonisolated(unsafe) public static var configOverride: URL?

    /// Creates an owner-only directory (and any missing parents).
    public static func ensurePrivateDir(_ url: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}
