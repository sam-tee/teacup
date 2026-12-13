import AppKit
import os

/// Logging subsystem: the running bundle's ID, so a dev build (`….dev`) logs separately from
/// the installed copy. `/usr/bin/log stream --predicate 'subsystem == "party.samtee.TeaWM.dev"'`.
public enum Log {
    /// The app's own ID when there's no bundle (a bare binary); set by `TeaApp.main`.
    nonisolated(unsafe) static var fallbackSubsystem = AppSpec.teacup.bundleID
    public static var subsystem: String { Bundle.main.bundleIdentifier ?? fallbackSubsystem }
    public static func logger(_ category: String) -> Logger { Logger(subsystem: subsystem, category: category) }
}

let log = Log.logger("teakit")
let configLog = Log.logger("config")
let inputLog = Log.logger("input")
let ipcLog = Log.logger("ipc")
let keybindLog = Log.logger("keybinds")

/// Entry point shared by the three executables.
///
/// One binary, two roles, as in mac-utils:
///  * launched with no command (LaunchServices, a login item, `open`) → menubar app;
///  * invoked as its CLI name (`teacup`, `tea-wm`, `tea-utils`) or with any command → CLI
///    client that forwards argv to the running app.
/// A leading `--config FILE` is taken off first and applies to either role.
public enum TeaApp {
    public static func main(_ spec: AppSpec, modules makeModules: @escaping @MainActor () -> [TeaModule]) -> Never {
        signal(SIGPIPE, SIG_IGN)
        Log.fallbackSubsystem = spec.bundleID

        let argv = CommandLine.arguments
        let cliArgs: [String]
        do {
            let split = try splitConfigOption(dropSystemArguments(Array(argv.dropFirst())))
            Paths.configOverride = split.config
            cliArgs = split.rest
        } catch {
            FileHandle.standardError.write(Data("\(spec.cliName): \(error)\n".utf8))
            exit(2)
        }
        // Case-sensitive on purpose: the bundle executable is `Teacup`, the CLI link `teacup`.
        let invokedAs = URL(fileURLWithPath: argv[0]).lastPathComponent

        guard cliArgs.isEmpty && invokedAs != spec.cliName else {
            // The modules only describe themselves here (config sections, commands); nothing
            // is started.
            let code = MainActor.assumeIsolated {
                let modules = makeModules()
                checkModules(modules, against: spec)
                return CLI(app: spec, modules: modules).run(cliArgs)
            }
            exit(code)
        }

        MainActor.assumeIsolated {
            let modules = makeModules()
            // The executable's module list and AppSpec's table must agree, or the
            // no-double-running check would protect the wrong modules.
            checkModules(modules, against: spec)
            let app = NSApplication.shared
            let delegate = AppDelegate(spec: spec, modules: modules)
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            withExtendedLifetime(delegate) { app.run() }
        }
        exit(0)
    }
}
