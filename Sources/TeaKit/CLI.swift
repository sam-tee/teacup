import Foundation

/// The CLI side: a thin client that forwards argv to the running menubar app.
///
/// Unlike mac-utils it never launches the app: starting a window manager as a side effect of
/// `status` would be a surprise, and the conflict check might refuse it anyway.
struct CLI {
    let app: AppSpec

    var socketPath: String { Paths.socket(for: app).path }

    func run(_ args: [String]) -> Int32 {
        switch args.first {
        case nil, "help", "-h", "--help":
            print(usageText(for: app))
            return 0
        case "version", "--version":
            print("\(app.cliName) \(appVersion)")
            return 0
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

    func exchange(fd: Int32, args: [String]) -> Int32 {
        defer { close(fd) }
        guard UnixSocket.send(IPCRequest(args: args), on: fd) else {
            eprint("\(app.cliName): failed to send request")
            return 1
        }
        guard let line = UnixSocket.readLine(fd),
              let resp = try? JSONDecoder().decode(IPCResponse.self, from: line)
        else {
            eprint("\(app.cliName): no response from \(app.name) (did it quit or crash?)")
            return 1
        }
        if !resp.stdout.isEmpty { FileHandle.standardOutput.write(Data(terminated(resp.stdout).utf8)) }
        if !resp.stderr.isEmpty { FileHandle.standardError.write(Data(terminated(resp.stderr).utf8)) }
        return resp.code
    }

    func terminated(_ s: String) -> String { s.hasSuffix("\n") ? s : s + "\n" }

    func eprint(_ s: String) {
        FileHandle.standardError.write(Data(terminated(s).utf8))
    }
}
