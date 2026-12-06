import Foundation
import WebKit

// Apps write their helper's manifest for Chrome only, so Hush reads Chrome's folder.
@MainActor
final class NativeHosts {
    enum Failure: LocalizedError {
        case missing, forbidden, broken

        var errorDescription: String? {
            switch self {
            case .missing: "Specified native messaging host not found."
            case .forbidden: "Access to the specified native messaging host is forbidden."
            case .broken: "Error when communicating with the native messaging host."
            }
        }
    }

    private struct Manifest: Decodable {
        let name: String
        let path: String
        let type: String?
        let allowed_origins: [String]?
    }

    private let folder: URL?

    // A test instance reads only a home folder its test made, so it never finds a helper the user's own apps installed.
    init(testing: Bool) {
        let fixed = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]
        let home = fixed ?? (testing ? nil : NSHomeDirectory())
        folder = home.map { URL(fileURLWithPath: $0).appending(path: "Library/Application Support/Google/Chrome/NativeMessagingHosts") }
    }

    private func helper(_ name: String, for origin: String) -> Result<URL, Failure> {
        let plain = name.range(of: "^[a-z0-9_]+(\\.[a-z0-9_]+)*$", options: .regularExpression) != nil
        guard plain, let folder, let data = try? Data(contentsOf: folder.appending(path: "\(name).json")),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data), manifest.name == name,
              manifest.type ?? "stdio" == "stdio", manifest.path.hasPrefix("/") else {
            Log.line("native messaging: no helper for the name an extension asked for")
            return .failure(.missing)
        }
        guard manifest.allowed_origins?.contains(origin) == true else {
            Log.line("native messaging: a helper refused, since its app didn't name this extension")
            return .failure(.forbidden)
        }
        return .success(URL(fileURLWithPath: manifest.path))
    }

    func send(_ message: Any, to name: String, from origin: String, reply: @escaping (Any?, (any Error)?) -> Void) {
        let found = helper(name, for: origin)
        guard case .success(let path) = found else {
            if case .failure(let failure) = found { reply(nil, failure) }
            return
        }
        guard let body = Link.frame(message), let link = Link(path, origin: origin) else { return reply(nil, Failure.broken) }
        // A helper that never answers holds its read forever, so each read gets a thread of its own outside the shared pool.
        Thread.detachNewThread {
            link.write(body)
            let answer = link.read()
            link.end("answered")
            DispatchQueue.main.async { answer.map { reply($0, nil) } ?? reply(nil, Failure.broken) }
        }
    }

    func connect(_ port: WKWebExtension.MessagePort, to name: String, from origin: String, worker: NSObject?) -> (any Error)? {
        let found = helper(name, for: origin)
        guard case .success(let path) = found else {
            if case .failure(let failure) = found { return failure }
            return Failure.broken
        }
        guard let link = Link(path, origin: origin) else { return Failure.broken }
        Log.line("native messaging: helper \(link.pid) started, \(Link.running) running")
        // WebKit frees a port with no disconnect call when its extension unloads, so the port's own end ends the helper.
        objc_setAssociatedObject(port, &Self.portEnd, PortEnd(link), .OBJC_ASSOCIATION_RETAIN)
        port.messageHandler = { message, _ in
            guard let message, let body = Link.frame(message) else { return }
            link.queue.async { link.write(body) }
        }
        port.disconnectHandler = { _ in link.end("its port disconnected") }
        // Once any port of a worker closes, WebKit forgets the rest and unloads the worker with no word to them, so the worker's view tells when it goes.
        if let worker {
            let token = WorkerEnd(port, link)
            objc_setAssociatedObject(worker, Unmanaged.passUnretained(token).toOpaque(), token, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        Thread.detachNewThread { [weak port] in
            while let message = link.read() {
                DispatchQueue.main.async { port?.sendMessage(message) { _ in } }
            }
            link.end("it closed its output")
            DispatchQueue.main.async {
                if port?.isDisconnected == false { port?.disconnect() }
            }
        }
        return nil
    }

    nonisolated(unsafe) private static var portEnd = 0
}

private final class PortEnd {
    private let link: Link
    init(_ link: Link) { self.link = link }
    deinit { link.end("its port was freed") }
}

private final class WorkerEnd {
    private weak var port: WKWebExtension.MessagePort?
    private weak var link: Link?
    init(_ port: WKWebExtension.MessagePort, _ link: Link) { (self.port, self.link) = (port, link) }
    // WebKit holds the dead worker's port, so it's disconnected too.
    deinit {
        link?.end("its worker went")
        guard let port else { return }
        DispatchQueue.main.async { if !port.isDisconnected { port.disconnect() } }
    }
}

// One running helper, spoken to in Chrome's framing: a 4 byte little endian length before each JSON message.
private final class Link: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    let queue = DispatchQueue(label: "native helper writes")
    var pid: Int32 { process.processIdentifier }
    private var ended = false
    private static let lock = NSLock()
    nonisolated(unsafe) private static var count = 0
    static var running: Int { lock.withLock { count } }

    init?(_ path: URL, origin: String) {
        process.executableURL = path
        process.arguments = [origin]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // A write to a helper that already quit raises SIGPIPE, which would end Hush, so the signal is off first.
        signal(SIGPIPE, SIG_IGN)
        do { try process.run() } catch {
            Log.line("native messaging: a helper didn't start: \((error as NSError).code)")
            return nil
        }
        Self.lock.withLock { Self.count += 1 }
    }

    static func frame(_ message: Any) -> Data? {
        guard JSONSerialization.isValidJSONObject([message]),
              let body = try? JSONSerialization.data(withJSONObject: message, options: .fragmentsAllowed) else { return nil }
        var size = UInt32(body.count).littleEndian
        return Data(bytes: &size, count: 4) + body
    }

    func write(_ framed: Data) {
        try? input.fileHandleForWriting.write(contentsOf: framed)
    }

    func read() -> Any? {
        guard let head = take(4) else { return nil }
        let size = head.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        // Chrome refuses a helper's message over 1 MB, so a bigger length means the helper speaks something else.
        guard size <= 1_048_576, let body = take(Int(size)) else { return nil }
        return try? JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed)
    }

    private func take(_ count: Int) -> Data? {
        var got = Data()
        while got.count < count {
            guard let more = try? output.fileHandleForReading.read(upToCount: count - got.count), !more.isEmpty else { return nil }
            got.append(more)
        }
        return got
    }

    // The port's disconnect, its release and the read's end can each come first, so only the first one ends the helper.
    func end(_ why: String) {
        let first = Self.lock.withLock {
            guard !ended else { return false }
            ended = true
            Self.count -= 1
            return true
        }
        guard first else { return }
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        Log.line("native messaging: helper \(pid) ended, since \(why), \(Self.running) running")
    }
}
