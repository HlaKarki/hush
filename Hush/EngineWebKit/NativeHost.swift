import Foundation
import HushCore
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
    private let testHome: String?

    // A test instance reads only a home folder its test made, so it never finds a helper the user's own apps installed.
    init(testing: Bool) {
        let fixed = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]
        testHome = testing ? fixed : nil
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
        guard let body = Link.frame(message) else { return reply(nil, Failure.broken) }
        // A helper that never answers holds its read forever, so each read gets a thread of its own outside the shared pool.
        // A launch can take 600 ms on a busy Mac, so the helper starts on that thread too.
        Thread.detachNewThread { [testHome] in
            let link = Link(path, origin: origin, testHome: testHome)
            guard link.start() else { return DispatchQueue.main.async { reply(nil, Failure.broken) } }
            link.write(body)
            let answer = link.read()
            DispatchQueue.main.async { answer.map { reply($0, nil) } ?? reply(nil, Failure.broken) }
            let refused = link.refused()
            link.end(refused ?? (answer == nil ? "it gave no answer" : "answered"), always: refused != nil)
        }
    }

    func connect(_ port: WKWebExtension.MessagePort, to name: String, from origin: String, worker: NSObject?) -> (any Error)? {
        let found = helper(name, for: origin)
        guard case .success(let path) = found else {
            if case .failure(let failure) = found { return failure }
            return Failure.broken
        }
        let link = Link(path, origin: origin, testHome: testHome)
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
        // A launch can take 600 ms on a busy Mac, so the helper starts on its write queue, ahead of every message the port sends it.
        // WebKit hands a message posted before connect answers back to the extension's own port, so connect still answers at once.
        link.queue.async { [weak port] in
            guard link.start() else {
                DispatchQueue.main.async { if port?.isDisconnected == false { port?.disconnect(throwing: Failure.broken) } }
                return
            }
            Thread.detachNewThread { [weak port] in
                while let message = link.read() {
                    DispatchQueue.main.async { port?.sendMessage(message) { _ in } }
                }
                // end() stops a helper that still runs, and that would look like one killed before its first word, so the check comes first.
                let refused = link.refused()
                link.end(refused ?? "it closed its output", always: refused != nil)
                DispatchQueue.main.async {
                    guard let port, !port.isDisconnected else { return }
                    // WebKit doesn't pass this error on to the extension yet, so its port closes with no reason.
                    if refused != nil { port.disconnect(throwing: Failure.broken) } else { port.disconnect() }
                }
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
    private static let disclaim = Bundle.main.bundleURL.appending(path: "Contents/MacOS/hush-disclaim")
    private let path: URL
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let exited = DispatchSemaphore(value: 0)
    // Only the reading thread uses it.
    private var heard = false
    let queue = DispatchQueue(label: "native helper writes")
    private var started = false
    private var ended = false
    private var endedWhy = ""
    private static let lock = NSLock()
    nonisolated(unsafe) private static var count = 0
    static var running: Int { lock.withLock { count } }
    // An extension whose app is closed starts its helper again every 10 s for days, so only the 1st, 2nd, 4th, 8th start and so on is logged, each with its end.
    nonisolated(unsafe) private static var starts = 0
    private var logged = false

    init(_ path: URL, origin: String, testHome: String?) {
        self.path = path
        // macOS lets a program Hush starts into what Hush may open, so hush-disclaim makes the helper answer for itself.
        process.executableURL = Self.disclaim
        process.arguments = [path.path, origin]
        process.environment = ChildEnvironment.own(testHome: testHome)
        process.terminationHandler = { [exited] _ in exited.signal() }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
    }

    // Callers run this off the main thread, and false means the launch failed or the helper ended before it finished.
    func start() -> Bool {
        guard !Self.lock.withLock({ ended }) else { return false }
        for (name, file) in [("the helper", path), ("hush-disclaim", Self.disclaim)] where !FileManager.default.isExecutableFile(atPath: file.path) {
            Log.line("native messaging: a helper didn't start: \(name) isn't an executable file")
            return false
        }
        // A write to a helper that already quit raises SIGPIPE, which would end Hush, so the signal is off first.
        signal(SIGPIPE, SIG_IGN)
        do { try process.run() } catch {
            Log.line("native messaging: a helper didn't start: \((error as NSError).code)")
            return false
        }
        let (late, start): (String?, Int) = Self.lock.withLock {
            guard !ended else { return (endedWhy, Self.starts) }
            started = true
            Self.count += 1
            Self.starts += 1
            logged = Self.starts & (Self.starts - 1) == 0
            return (nil, Self.starts)
        }
        // end() leaves the process alone until it has started, so a helper ended during its launch is stopped here.
        if let late {
            try? input.fileHandleForWriting.close()
            process.terminate()
            Log.line("native messaging: helper \(process.processIdentifier) ended as it started, since \(late), \(Self.running) running")
            return false
        }
        if logged { Log.line("native messaging: helper \(process.processIdentifier) started, start \(start) of this launch, \(Self.running) running") }
        return true
    }

    static func frame(_ message: Any) -> Data? {
        guard JSONSerialization.isValidJSONObject([message]),
              let body = try? JSONSerialization.data(withJSONObject: message, options: .fragmentsAllowed) else { return nil }
        var size = UInt32(body.count).littleEndian
        return Data(bytes: &size, count: 4) + body
    }

    func write(_ framed: Data) {
        // Nothing reads the pipe before a launch, so a write there would fill its buffer and wait forever.
        guard Self.lock.withLock({ started }) else { return }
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
            heard = true
            got.append(more)
        }
        return got
    }

    // hush-disclaim exits with 71 when macOS won't run the helper. A helper's output can close just before it exits, so this waits for the exit.
    func refused() -> String? {
        guard !heard, exited.wait(timeout: .now() + 1) == .success, !Self.lock.withLock({ ended }) else { return nil }
        if process.terminationReason == .uncaughtSignal { return "signal \(process.terminationStatus) ended it before it spoke" }
        return process.terminationStatus == 71 ? "macOS refused to run it" : nil
    }

    // The port's disconnect, its release and the read's end can each come first, so only the first one ends the helper.
    func end(_ why: String, always: Bool = false) {
        let running = Self.lock.withLock {
            guard !ended else { return false }
            ended = true
            endedWhy = why
            if started { Self.count -= 1 }
            return started
        }
        guard running else { return }
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        if logged || always { Log.line("native messaging: helper \(process.processIdentifier) ended, since \(why), \(Self.running) running") }
    }
}
