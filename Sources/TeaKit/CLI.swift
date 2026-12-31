import Foundation

/// The CLI side: a thin client that forwards argv to the running menubar app, except for
/// `config`, which runs here.
///
/// It never launches the app: starting a window manager as a side effect of
/// `status` would be a surprise, and the conflict check might refuse it anyway.
@MainActor
struct CLI {
    let app: AppSpec
    let modules: [TeaModule]

    var socketPath: String { Paths.socket(for: app).path }

    func run(_ args: [String]) -> Int32 {
        switch args.first {
        case nil, "help", "-h", "--help":
            print(usageText(for: app, commands: modules.flatMap(\.commands)))
            return 0
        case "version", "--version":
            print("\(app.cliName) \(appVersion)")
            return 0
        case "config":
            return config(Array(args.dropFirst()))
        case "quit":
            guard let fd = try? UnixSocket.connect(socketPath) else {
                eprint("\(app.name) is not running")
                return 0
            }
            return exchange(fd: fd, args: args)
        default:
            guard let fd = try? UnixSocket.connect(socketPath) else {
                eprint("\(app.cliName): \(app.name) is not running (no control socket at \(socketPath))")
                return 1
            }
            return exchange(fd: fd, args: args)
        }
    }

    /// Local, with no app: nix runs `config check` at build time, in the sandbox.
    func config(_ args: [String]) -> Int32 {
        let schema = configSchema(for: app, modules: modules)
        switch (args.first, args.count) {
        case ("check", 1), ("check", 2):
            let path = args.count == 2 ? absolute(args[1]) : Paths.configFile.path
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
                eprint("\(path): cannot read")
                return 1
            }
            let result = schema.parse(text)
            for p in result.problems { eprint("\(path): \(p)") }
            guard result.problems.isEmpty else { return 1 }
            print("\(path): OK")
            return 0
        case ("path", 1):
            print(Paths.configFile.path)
            return 0
        case ("default", 1):
            print(schema.defaultTOML, terminator: "")
            return 0
        default:
            eprint("usage: \(app.cliName) config check [FILE] | config path | config default")
            return 2
        }
    }

    private func absolute(_ path: String) -> String {
        URL(fileURLWithPath: NSString(string: path).expandingTildeInPath,
            relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true))
            .standardizedFileURL.path
    }

    func exchange(fd: Int32, args: [String]) -> Int32 {
        defer { close(fd) }
        guard UnixSocket.send(IPCRequest(args: args), on: fd) else {
            eprint("\(app.cliName): failed to send request")
            return 1
        }
        // No limit: this is our own app's answer, and `clip get` can print a large item.
        guard let line = UnixSocket.readLine(fd, limit: .max),
              let resp = try? JSONDecoder().decode(IPCResponse.self, from: line)
        else {
            eprint("\(app.cliName): no response from \(app.name) (did it quit or crash?)")
            return 1
        }
        // Not `FileHandle.write`, which crashes if the reader has gone (`teacup status | head -1`).
        if !resp.stdout.isEmpty { UnixSocket.writeAll(STDOUT_FILENO, Data(terminated(resp.stdout).utf8)) }
        if !resp.stderr.isEmpty { eprint(resp.stderr) }
        return resp.code
    }

    func terminated(_ s: String) -> String { s.hasSuffix("\n") ? s : s + "\n" }

    func eprint(_ s: String) {
        UnixSocket.writeAll(STDERR_FILENO, Data(terminated(s).utf8))
    }
}
