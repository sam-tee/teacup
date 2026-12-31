import Foundation

/// Accepts CLI connections on a Unix socket. Each request runs on the main actor;
/// if the client disconnects first (e.g. Ctrl-C), the handling task is cancelled.
final class IPCServer: @unchecked Sendable {
    typealias Handler = @MainActor @Sendable ([String]) async -> IPCResponse

    private let path: String
    private let handler: Handler
    private var listenFD: Int32 = -1

    init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    func start() throws {
        listenFD = try UnixSocket.listen(path)
        let thread = Thread { [self] in acceptLoop() }
        thread.name = "ipc-accept"
        thread.start()
    }

    func stop() {
        if listenFD >= 0 { close(listenFD) }
        unlink(path)
    }

    private func acceptLoop() {
        while true {
            let client = accept(listenFD, nil, nil)
            if client < 0 {
                switch errno {
                case EBADF, EINVAL, ENOTSOCK: // closed by `stop`
                    return
                case EINTR, ECONNABORTED:
                    continue
                default:
                    // Out of file descriptors or memory, say: that can pass, and without this
                    // loop the CLI would be cut off until a restart.
                    let e = errno
                    ipcLog.error("accept failed: \(String(cString: strerror(e)), privacy: .public); trying again")
                    usleep(200_000)
                    continue
                }
            }
            var one: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global().async { [self] in serve(client) }
        }
    }

    private func serve(_ fd: Int32) {
        guard let line = UnixSocket.readLine(fd),
              let req = try? JSONDecoder().decode(IPCRequest.self, from: line)
        else {
            close(fd)
            return
        }
        let handler = self.handler
        let task = Task { @MainActor in await handler(req.args) }

        // Client hang-up (EOF) cancels the command, e.g. closing an open colour picker.
        let hangup = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global())
        let sourceDone = DispatchSemaphore(value: 0)
        hangup.setEventHandler {
            var buf = [UInt8](repeating: 0, count: 256)
            if read(fd, &buf, buf.count) <= 0 {
                task.cancel()
                hangup.cancel()
            }
        }
        hangup.setCancelHandler { sourceDone.signal() }
        hangup.resume()

        Task.detached {
            let response = await task.value
            // Blocking bits off the cooperative pool: make sure the hang-up source has
            // fully stopped touching `fd` before we write and close it.
            DispatchQueue.global().async {
                hangup.cancel()
                sourceDone.wait()
                UnixSocket.send(response, on: fd)
                close(fd)
            }
        }
    }
}
