import Foundation
import HushCore

// What a task or a lent tab keeps for hush-agent between its calls: reports it hasn't read yet, the downloads its
// calls wait on, and the calls waiting on the user's answer.
@MainActor
final class AgentInbox {
    private(set) var events: [JSON] = []
    private(set) var downloading: Set<String> = []
    private var askWaiters: [AskWaiter] = []
    private var settleWaiters: [SettleWaiter] = []

    // A page that keeps redirecting would grow this forever while nobody asks, so only the newest stay.
    func report(_ event: JSON) {
        events.append(event)
        if events.count > 100 { events.removeFirst(events.count - 100) }
    }

    // False for a download's end that this inbox never saw start.
    @discardableResult
    func track(_ download: PageDownload) -> Bool {
        if download.state == .started {
            downloading.insert(download.id)
            return true
        }
        return downloading.remove(download.id) != nil
    }

    func settleIfIdle() {
        if downloading.isEmpty { releaseSettleWaiters() }
    }

    func releaseSettleWaiters() {
        let waiters = settleWaiters
        settleWaiters = []
        for waiter in waiters { waiter.finish() }
    }

    // A download the agent's code just started is usually done within seconds, so its result can carry the path.
    func take(settle ms: Double?) async -> [JSON] {
        if let ms, !downloading.isEmpty {
            await SettleWaiter.wait(ms / 1000) { settleWaiters.append($0) }
        }
        defer { events = [] }
        return events
    }

    func waitForAnswer(wait: TimeInterval, timeout: ControlFailure) async throws -> JSON {
        try await withCheckedThrowingContinuation { continuation in
            let waiter = AskWaiter(continuation)
            askWaiters.append(waiter)
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                MainActor.assumeIsolated {
                    self?.askWaiters.removeAll { $0 === waiter }
                    waiter.finish(.failure(timeout))
                }
            }
        }
    }

    // The caller finishes the waiters once it has settled the rest of the task, so the answer comes last.
    func takeWaiters() -> [AskWaiter] {
        defer { askWaiters = [] }
        return askWaiters
    }

    static func text(_ args: [String: JSON], key: String) throws -> String {
        let text = (try args.required(key) as String).trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...300).contains(text.count) else { throw ControlFailure("bad_args", "\(key) must be 1 to 300 characters") }
        return text
    }

    static func logEntry(_ args: [String: JSON]) throws -> [String: JSON] {
        guard case .object(let entry)? = args["entry"] else { throw ControlFailure("bad_args", "args.entry must be an object") }
        return entry
    }

    static func appendLog(_ entry: [String: JSON], task: String, root: URL) {
        do { try TaskStore.appendLog(entry, task: task, root: root) } catch {
            Log.line("FAIL log.jsonl for \(task) failed to write: \(error)")
        }
    }

    static func waitSeconds(_ args: [String: JSON], default fallback: Double = 600) -> TimeInterval {
        min(max(args["wait_s"]?.number ?? fallback, 1), 600)
    }
}

@MainActor
extension [AskWaiter] {
    func finish(_ result: Result<JSON, Error>) {
        for waiter in self { waiter.finish(result) }
    }
}

@MainActor
final class AskWaiter {
    private var continuation: CheckedContinuation<JSON, Error>?

    init(_ continuation: CheckedContinuation<JSON, Error>) {
        self.continuation = continuation
    }

    func finish(_ result: Result<JSON, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

@MainActor
final class SettleWaiter {
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func finish() {
        continuation?.resume()
        continuation = nil
    }

    static func wait(_ seconds: TimeInterval, hold: (SettleWaiter) -> Void) async {
        await withCheckedContinuation { continuation in
            let waiter = SettleWaiter(continuation)
            hold(waiter)
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { waiter.finish() } }
        }
    }
}
