import Foundation

enum UnixListenerError: Error, CustomStringConvertible {
    case pathTooLong(String)
    case posix(String, Int32)

    var description: String {
        switch self {
        case .pathTooLong(let path): "socket path is over 103 bytes: \(path)"
        case .posix(let call, let code): "\(call) failed: \(String(cString: strerror(code)))"
        }
    }
}

enum UnixListener {
    static func listen(at path: String) throws -> Int32 {
        // A client that connects between bind and listen gets refused, so the socket moves into place only once it accepts.
        let staging = path + ".new"
        unlink(staging)
        let fd = try bindAndListen(at: staging)
        guard rename(staging, path) == 0 else {
            let code = errno
            Darwin.close(fd)
            unlink(staging)
            throw UnixListenerError.posix("rename", code)
        }
        return fd
    }

    // macOS gives an accepted socket the listener's O_NONBLOCK, so its writes go through an Outbox.
    static func accept(_ listenFD: Int32) -> Int32? {
        let fd = Darwin.accept(listenFD, nil, nil)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        return fd
    }

    private static func bindAndListen(at path: String) throws -> Int32 {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw UnixListenerError.pathTooLong(path) }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw UnixListenerError.posix("socket", errno) }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else {
            let code = errno
            Darwin.close(fd)
            throw UnixListenerError.posix("bind", code)
        }
        chmod(path, 0o600)
        guard Darwin.listen(fd, 8) == 0 else {
            let code = errno
            Darwin.close(fd)
            throw UnixListenerError.posix("listen", code)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        return fd
    }
}
