import Foundation
import TouchBarCore

/// One helper process talking to the app. All use of the file descriptor happens on `queue`,
/// so a reply can never be written to a descriptor that was already closed (and possibly reused).
final class Connection {
    private let fd: Int32
    private let queue: DispatchQueue
    private var source: DispatchSourceRead? // queue only
    private var closed = false // queue only
    private var onHangUp: (() -> Void)? // main only

    init(fd: Int32, queue: DispatchQueue) {
        self.fd = fd
        self.queue = queue
    }

    /// Calls `handler` on the main thread if the helper goes away before it was answered:
    /// Claude Code stopped waiting, so the question no longer needs an answer.
    func notifyOnHangUp(_ handler: @escaping () -> Void) {
        onHangUp = handler
        queue.async { [self] in
            guard !closed else { return }
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in
                guard let self, !self.closed else { return }
                var buffer = [UInt8](repeating: 0, count: 256)
                let count = read(self.fd, &buffer, buffer.count)
                guard count <= 0 else { return } // the helper never sends more; ignore stray bytes
                self.shutdown()
                DispatchQueue.main.async {
                    let handler = self.onHangUp
                    self.onHangUp = nil
                    handler?()
                }
            }
            let fd = self.fd
            source.setCancelHandler { Darwin.close(fd) }
            self.source = source
            source.resume()
        }
    }

    /// Sends one line back and hangs up.
    func reply(_ line: String) {
        onHangUp = nil
        queue.async { [self] in
            guard !closed else { return }
            UnixSocket.writeLine(fd, line)
            shutdown()
        }
    }

    func close() {
        onHangUp = nil
        queue.async { [self] in shutdown() }
    }

    private func shutdown() {
        guard !closed else { return }
        closed = true
        if let source {
            source.cancel() // its cancel handler closes the descriptor
            self.source = nil
        } else {
            Darwin.close(fd)
        }
    }
}

/// Listens on the Unix socket and hands each message to `handler` on the main thread.
final class SocketServer {
    private let path: String
    private let handler: (ClientMessage, Connection) -> Void
    private let acceptQueue = DispatchQueue(label: "ctb.accept")
    private let ioQueue = DispatchQueue(label: "ctb.io")
    private var listener: Int32 = -1 // kept for reference; only the accept queue uses the descriptor
    private var source: DispatchSourceRead?

    init(path: String, handler: @escaping (ClientMessage, Connection) -> Void) {
        self.path = path
        self.handler = handler
    }

    /// Returns false if the socket could not be opened, which normally means the app is already running.
    func start() -> Bool {
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard let fd = UnixSocket.listen(path: path) else { return false }
        listener = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in self?.acceptOne(fd) }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        self.source = source
        return true
    }

    func stop() {
        // The listening socket is closed by the source's cancel handler, on the queue that uses it.
        source?.cancel()
        source = nil
        unlink(path)
    }

    /// Runs on `acceptQueue`, which is serial, so messages are handled in the order they arrive.
    private func acceptOne(_ listener: Int32) {
        guard let client = UnixSocket.accept(listener) else { return }
        // The helper sends its one line immediately; a client that does not is not waited for.
        guard let line = UnixSocket.readLine(client, timeout: 1), let message = ClientMessage(wire: line) else {
            UnixSocket.close(client)
            return
        }
        let connection = Connection(fd: client, queue: ioQueue)
        DispatchQueue.main.async { [handler] in handler(message, connection) }
    }
}
