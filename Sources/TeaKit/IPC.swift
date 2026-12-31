import Foundation

/// From the app bundle's `Info.plist`, which the build writes from `nix/package.nix`. A bare
/// binary (`swift run`) has none.
public let appVersion: String = {
    let key = "CFBundleShortVersionString"
    if let v = Bundle.main.object(forInfoDictionaryKey: key) as? String { return v }
    // Run as the CLI, through the `bin/teacup` symlink, the main bundle is the symlink's
    // directory: look for the app around the real executable (Teacup.app/Contents/MacOS/Teacup).
    let macOS = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
    let app = macOS?.deletingLastPathComponent().deletingLastPathComponent()
    return app.flatMap { Bundle(url: $0) }?.object(forInfoDictionaryKey: key) as? String ?? "dev"
}()

/// One request per connection: the CLI sends its argv, the app replies with
/// what to print and the exit code. Both are a single JSON line.
public struct IPCRequest: Codable, Sendable {
    public var args: [String]
    public init(args: [String]) { self.args = args }
}

public struct IPCResponse: Codable, Sendable {
    public var stdout: String
    public var stderr: String
    public var code: Int32

    public init(stdout: String = "", stderr: String = "", code: Int32 = 0) {
        self.stdout = stdout
        self.stderr = stderr
        self.code = code
    }

    public static func ok(_ out: String = "") -> IPCResponse { IPCResponse(stdout: out) }
    public static func fail(_ err: String, code: Int32 = 1) -> IPCResponse { IPCResponse(stderr: err, code: code) }
}

/// Minimal blocking Unix-domain socket helpers shared by the CLI and the app.
public enum UnixSocket {
    public struct Error: Swift.Error, CustomStringConvertible {
        public let call: String
        public let errno: Int32
        public var description: String { "\(call): \(String(cString: strerror(errno)))" }
    }

    private static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count <= capacity else { throw Error(call: "socket path too long", errno: ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            bytes.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    private static func makeSocket() throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Error(call: "socket", errno: errno) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    public static func connect(_ path: String) throws -> Int32 {
        let fd = try makeSocket()
        let rc = try withAddress(path) { Darwin.connect(fd, $0, $1) }
        guard rc == 0 else {
            let e = errno
            close(fd)
            throw Error(call: "connect", errno: e)
        }
        return fd
    }

    /// Binds and listens, replacing any stale socket file. Socket is owner-only.
    public static func listen(_ path: String) throws -> Int32 {
        unlink(path)
        let fd = try makeSocket()
        let rc = try withAddress(path) { Darwin.bind(fd, $0, $1) }
        guard rc == 0 else {
            let e = errno
            close(fd)
            throw Error(call: "bind", errno: e)
        }
        chmod(path, 0o600)
        guard Darwin.listen(fd, 16) == 0 else {
            let e = errno
            close(fd)
            throw Error(call: "listen", errno: e)
        }
        return fd
    }

    /// Reads up to and excluding the first newline. Returns nil on EOF before a newline.
    public static func readLine(_ fd: Int32, limit: Int = 16 << 20) -> Data? {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while data.count < limit {
            let n = read(fd, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return nil }
            if let nl = buf[0..<n].firstIndex(of: UInt8(ascii: "\n")) {
                data.append(contentsOf: buf[0..<nl])
                return data
            }
            data.append(contentsOf: buf[0..<n])
        }
        return nil
    }

    @discardableResult
    public static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = write(fd, raw.baseAddress! + off, raw.count - off)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return false }
                off += n
            }
            return true
        }
    }

    @discardableResult
    public static func send<T: Encodable>(_ value: T, on fd: Int32) -> Bool {
        guard var data = try? JSONEncoder().encode(value) else { return false }
        data.append(UInt8(ascii: "\n"))
        return writeAll(fd, data)
    }
}
