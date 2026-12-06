import Foundation

// A Unix socket holds about 8 KB, so writes to a non-blocking fd keep what it can't take yet and send it once the
// fd drains. Every call runs on the queue the outbox was made with.
final class Outbox {
    private let fd: Int32
    private let source: DispatchSourceWrite
    private let failed: () -> Void
    private var chunks: [Data] = []
    private var head = 0
    private var offset = 0
    private var armed = false
    private var cancelled = false

    init(fd: Int32, queue: DispatchQueue, failed: @escaping () -> Void) {
        self.fd = fd
        self.failed = failed
        source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.flush() }
    }

    // Releasing a suspended source crashes, so an outbox nobody cancelled cancels itself.
    deinit { cancel() }

    func send(_ data: Data) {
        guard !cancelled, !data.isEmpty else { return }
        chunks.append(data)
        if !armed { flush() }
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        if !armed { source.resume() }
        source.cancel()
    }

    private func flush() {
        while head < chunks.count {
            let chunk = chunks[head]
            let n = chunk.withUnsafeBytes { raw in Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset) }
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN { return wait() }
                chunks = []
                head = 0
                if armed { armed = false; source.suspend() }
                return failed()
            }
            offset += n
            if offset == chunk.count {
                head += 1
                offset = 0
            }
        }
        chunks.removeAll()
        head = 0
        if armed { armed = false; source.suspend() }
    }

    private func wait() {
        chunks.removeFirst(head)
        head = 0
        if !armed { armed = true; source.resume() }
    }
}
