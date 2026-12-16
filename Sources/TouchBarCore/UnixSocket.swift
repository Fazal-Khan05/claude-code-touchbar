import Foundation

/// Minimal line-oriented Unix domain sockets: one JSON document per line, in each direction.
public enum UnixSocket {
    private static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        // Leave room for the terminating NUL.
        guard !bytes.isEmpty, bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    private static func makeSocket() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        // Writing to a peer that has gone away must return an error, not kill the process.
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    public static func connect(path: String) -> Int32? {
        guard var address = address(path), let fd = makeSocket() else { return nil }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    /// Starts listening at `path`. Returns nil if something is already listening there;
    /// a socket file left behind by a crash is replaced.
    public static func listen(path: String) -> Int32? {
        guard var address = address(path) else { return nil }
        if let existing = connect(path: path) {
            Darwin.close(existing)
            return nil
        }
        unlink(path)
        guard let fd = makeSocket() else { return nil }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 32) == 0 else {
            Darwin.close(fd)
            return nil
        }
        chmod(path, 0o600) // only this user may talk to the app
        return fd
    }

    public static func accept(_ listener: Int32) -> Int32? {
        let fd = Darwin.accept(listener, nil, nil)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        // A client that stops reading must not be able to block a reply forever.
        var limit = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        return fd
    }

    @discardableResult
    public static func writeLine(_ fd: Int32, _ text: String) -> Bool {
        let bytes = Array((text + "\n").utf8)
        var sent = 0
        while sent < bytes.count {
            let n = bytes[sent...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                sent += n
            } else if n < 0, errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }

    /// Reads up to the first newline. Returns nil on timeout, hang-up, error, or an over-long line.
    public static func readLine(_ fd: Int32, timeout: TimeInterval, maxBytes: Int = 8 * 1024 * 1024) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        var collected = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return nil }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32(min(remaining * 1_000, Double(Int32.max))) + 1)
            if ready < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if ready == 0 { return nil }
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return nil
            }
            if n == 0 { return nil } // the other side hung up before finishing a line
            if let newline = buffer[..<n].firstIndex(of: 0x0A) {
                collected.append(contentsOf: buffer[..<newline])
                return String(decoding: collected, as: UTF8.self)
            }
            collected.append(contentsOf: buffer[..<n])
            if collected.count > maxBytes { return nil }
        }
    }

    public static func close(_ fd: Int32) {
        Darwin.close(fd)
    }
}
