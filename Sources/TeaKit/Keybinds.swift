import Foundation

/// Runs `[keybinds]` commands: `/bin/sh -c COMMAND`, not waited for, with its output in the
/// log under the `keybinds` category. A fixed POSIX shell rather than `$SHELL` means a command behaves the same whatever your login shell
/// is, and the log is where to look when one does nothing.
@MainActor
enum KeybindRunner {
    /// Apps started by launchd get a bare PATH (/usr/bin:/bin:…), so add the usual nix and
    /// Homebrew profile directories, like nix-darwin's skhd agent does. The rest of the app's
    /// environment (HOME, USER, LANG, the dev run's XDG directories) is passed on as it is.
    static let environment: [String: String] = {
        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        let user = NSUserName()
        var path = [
            "\(home)/.nix-profile/bin",
            "/etc/profiles/per-user/\(user)/bin",
            "/run/current-system/sw/bin",
            "/nix/var/nix/profiles/default/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
        ]
        for p in (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
            where !path.contains(p)
        {
            path.append(p)
        }
        for p in ["/usr/bin", "/bin", "/usr/sbin", "/sbin"] where !path.contains(p) { path.append(p) }
        env["PATH"] = path.joined(separator: ":")
        return env
    }()

    static func run(_ bind: Keybind) {
        let id = bind.id
        let command = bind.command
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        p.environment = environment
        p.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        // Read on a background queue as output arrives, so a chatty command never fills the
        // pipe and blocks. Ends at EOF: when the command, and anything it left running with
        // the pipe, has gone. Until then the handler holds on to the pipe: released, it would
        // close, and something left running (`daemon &`) would be killed the next time it printed.
        pipe.fileHandleForReading.readabilityHandler = { [pipe] handle in
            _ = pipe
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                keybindLog.notice("\(id, privacy: .public): \(String(line), privacy: .public)")
            }
        }
        p.terminationHandler = { proc in
            let status = proc.terminationStatus
            if status == 0 {
                keybindLog.info("\(id, privacy: .public) finished")
            } else {
                keybindLog.warning("\(id, privacy: .public) exited \(status): \(command, privacy: .public)")
            }
        }
        do {
            try p.run()
            keybindLog.info("\(id, privacy: .public): ran \(command, privacy: .public) (pid \(p.processIdentifier))")
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            keybindLog.error("\(id, privacy: .public) failed to start: \(String(describing: error), privacy: .public)")
        }
    }
}
