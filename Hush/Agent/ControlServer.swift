import Foundation
import HushCore

// Sockets live on their own queue and only the handler hops to the main actor, so a slow client never blocks the UI thread.
final class ControlServer: @unchecked Sendable {
    // The client number tells AgentHost which connection holds a task, so the task outlives its agent by a timer only.
    typealias Handler = @MainActor (ControlRequest, Int) async -> ControlResponse
    typealias Closed = @MainActor (Int) -> Void

    let path: String
    private let handler: Handler
    private let clientClosed: Closed
    private var nextClient = 1
    private let queue = DispatchQueue(label: "dev.hla.hush.control")
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var connections: [Int32: Connection] = [:]

    init(path: String, handler: @escaping Handler, clientClosed: @escaping Closed) {
        self.path = path
        self.handler = handler
        self.clientClosed = clientClosed
    }

    func start() throws {
        listenFD = try UnixListener.listen(at: path)
        let source = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptOne() }
        source.resume()
        acceptSource = source
    }

    func stop() {
        queue.sync {
            acceptSource?.cancel()
            acceptSource = nil
            for connection in connections.values { connection.close() }
            connections.removeAll()
            if listenFD >= 0 { Darwin.close(listenFD) }
            listenFD = -1
        }
        unlink(path)
    }

    // A pushed event line has no id, so a client that only reads replies skips it.
    func push(_ data: Data, to client: Int) {
        queue.async { [weak self] in
            self?.connections.values.first { $0.client == client }?.send(data)
        }
    }

    private func acceptOne() {
        guard let fd = UnixListener.accept(listenFD) else { return }
        let client = nextClient
        nextClient += 1
        let closed = clientClosed
        let connection = Connection(fd: fd, client: client, queue: queue, handler: handler) { [weak self] fd in
            self?.connections[fd] = nil
            Task { @MainActor in closed(client) }
        }
        connections[fd] = connection
        connection.start()
    }
}

private final class Connection: @unchecked Sendable {
    let fd: Int32
    let client: Int
    private let queue: DispatchQueue
    private let handler: ControlServer.Handler
    private let onClose: (Int32) -> Void
    private var source: DispatchSourceRead?
    private var buffer = LineBuffer()
    private var chunk = [UInt8](repeating: 0, count: 64 * 1024)
    private var closed = false
    private lazy var outbox = Outbox(fd: fd, queue: queue) { [weak self] in self?.close() }

    init(fd: Int32, client: Int, queue: DispatchQueue, handler: @escaping ControlServer.Handler, onClose: @escaping (Int32) -> Void) {
        self.fd = fd
        self.client = client
        self.queue = queue
        self.handler = handler
        self.onClose = onClose
    }

    func start() {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        source.resume()
        self.source = source
    }

    func close() {
        guard !closed else { return }
        closed = true
        outbox.cancel()
        source?.cancel()
        Darwin.close(fd)
        onClose(fd)
    }

    private func readAvailable() {
        let n = read(fd, &chunk, chunk.count)
        guard n > 0 else { return close() }
        for line in buffer.append(Data(chunk[0..<n])) {
            switch ControlCodec.decode(line) {
            case .request(let request):
                let handler = handler
                let client = client
                Task { @MainActor [weak self] in
                    let response = await handler(request, client)
                    self?.queue.async { self?.write(response.encoded()) }
                }
            case .rejected(let response):
                write(response.encoded())
            }
        }
        if buffer.overflowed {
            write(ControlResponse.failed(id: nil, ControlFailure("too_large", "a request line passed 1 MB")).encoded())
            close()
        }
    }

    func send(_ data: Data) {
        write(data)
    }

    private func write(_ data: Data) {
        guard !closed else { return }
        outbox.send(data)
    }
}
