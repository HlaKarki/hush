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
    private var unknown = 0
    private let reader: CallerReader
    // Reading a program's signature opens its file, which can hang on a lost disk. The slowest of 400 reads at once took 0.4 s,
    // and hush-agent gives up on its first reply at 15 s, so the limit sits between.
    private static let readLimit: TimeInterval = 5
    private let beforeReply: () -> Void
    private let napAfter: TimeInterval
    private var activity: (any NSObjectProtocol)?
    private var holds = 0
    private lazy var rest: DispatchSourceTimer = {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.allowNap() }
        timer.resume()
        return timer
    }()

    var nap: (held: Bool, holds: Int) { queue.sync { (activity != nil, holds) } }

    // A connection still being read is left out.
    var callers: [(client: Int, caller: Caller?, readMs: Double)] {
        queue.sync { connections.values.compactMap { c in c.readMs.map { (c.client, c.caller, $0) } }.sorted { $0.client < $1.client } }
    }

    var unknownCallers: Int { queue.sync { unknown } }

    init(path: String, agent: URL, napAfter: TimeInterval, beforeReply: @escaping () -> Void, handler: @escaping Handler, clientClosed: @escaping Closed) {
        self.path = path
        reader = CallerReader(agent: agent)
        self.napAfter = napAfter
        self.beforeReply = beforeReply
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
            rest.cancel()
            allowNap()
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

    // macOS slows an app some minutes after the user leaves it, and agents work in Hush exactly then, so a request keeps it awake for a while.
    private func holdNap() {
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "An agent is working")
            holds += 1
        }
        rest.schedule(deadline: .now() + napAfter, leeway: .milliseconds(500))
    }

    private func allowNap() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func noteUnknown(_ client: Int) {
        unknown += 1
        Log.line("control client \(client) ended, changed or took too long before Hush could read which program it is")
    }

    private func acceptOne() {
        guard let fd = UnixListener.accept(listenFD) else { return }
        let began = DispatchTime.now().uptimeNanoseconds
        let peer = CallerReader.peer(of: fd)
        let client = nextClient
        nextClient += 1
        let closed = clientClosed
        let connection = Connection(fd: fd, client: client, queue: queue, handler: handler, beforeReply: beforeReply,
                                    onAgent: { [weak self] in self?.holdNap() }) { [weak self] fd in
            self?.connections[fd] = nil
            Task { @MainActor in closed(client) }
        }
        connections[fd] = connection
        // Its first request waits in the socket until Hush knows who sent it.
        TimeLimit.run(within: Self.readLimit, on: queue) { [reader] in
            peer.flatMap { reader.read($0) }
        } done: { [weak self] caller in
            if caller == nil { self?.noteUnknown(client) }
            connection.start(caller: caller, readMs: Double(DispatchTime.now().uptimeNanoseconds - began) / 1_000_000)
        }
    }
}

private final class Connection: @unchecked Sendable {
    let fd: Int32
    let client: Int
    private let queue: DispatchQueue
    private let handler: ControlServer.Handler
    private let beforeReply: () -> Void
    private let onAgent: () -> Void
    private let onClose: (Int32) -> Void
    private var source: DispatchSourceRead?
    private var buffer = LineBuffer()
    private var chunk = [UInt8](repeating: 0, count: 64 * 1024)
    private var closed = false
    private(set) var caller: Caller?
    private(set) var readMs: Double?
    private lazy var outbox = Outbox(fd: fd, queue: queue) { [weak self] in self?.close() }

    init(fd: Int32, client: Int, queue: DispatchQueue, handler: @escaping ControlServer.Handler, beforeReply: @escaping () -> Void,
         onAgent: @escaping () -> Void, onClose: @escaping (Int32) -> Void) {
        self.fd = fd
        self.client = client
        self.queue = queue
        self.handler = handler
        self.beforeReply = beforeReply
        self.onAgent = onAgent
        self.onClose = onClose
    }

    func start(caller: Caller?, readMs: Double) {
        guard !closed else { return }
        self.caller = caller
        self.readMs = readMs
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
                if !request.verb.hasPrefix("debug.") { onAgent() }
                let handler = handler
                let client = client
                Task { @MainActor [weak self] in
                    let response = await handler(request, client)
                    self?.queue.async {
                        self?.beforeReply()
                        self?.write(response.encoded())
                    }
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
