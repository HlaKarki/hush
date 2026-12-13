import Foundation
import HushCore

@MainActor
final class StoreFetch {
    // A test instance never reaches the network, so it has no endpoint unless its launch names a server of its own.
    let endpoint: StoreEndpoint?
    private let folder: URL
    private(set) var running = false { didSet { if running != oldValue { onChange?() } } }
    var onChange: (() -> Void)?

    init(endpoint: StoreEndpoint?, folder: URL) {
        self.endpoint = endpoint
        self.folder = folder
    }

    // One fetch runs at a time and its file goes when `use` returns, so anything in the folder at a start was left by a Hush that quit mid-way.
    func fetch(_ id: String, progress: @escaping @MainActor (StoreProgress?) -> Void = { _ in }, then use: (URL) async -> StoreFailure?) async -> StoreFailure? {
        guard let endpoint else {
            Log.line("store fetch refused in a test instance: \(id)")
            return .testing
        }
        guard !running else { return .busy }
        running = true
        let files = FileManager.default
        try? files.removeItem(at: folder)
        defer {
            try? files.removeItem(at: folder)
            running = false
        }
        do { try files.createDirectory(at: folder, withIntermediateDirectories: true) } catch { return .failed }
        let file = folder.appending(path: id + ".crx")
        let download = Download(endpoint: endpoint, file: file) { step in Task { @MainActor in progress(step) } }
        switch await download.run(endpoint.url(for: id)) {
        case .success(let bytes):
            Log.line("store fetch: \(id) \(bytes) bytes")
            progress(nil)
        case .failure(let failure):
            Log.line("store fetch failed: \(id) \(failure.code) after \(download.received) bytes")
            return failure
        }
        return await use(file)
    }

    // The check sends each extension's id and version and nothing else, so the store can say which have a newer one.
    func updates(_ asks: [UpdateAsk]) async -> Result<[String: UpdateAnswer], StoreFailure> {
        guard let endpoint else { return .failure(.testing) }
        let lookup = Lookup(endpoint: endpoint)
        switch await lookup.run(endpoint.updateCheck(asks)) {
        case .success(let data):
            guard let answers = UpdateAnswers.parse(data) else {
                Log.line("extension update check failed: badAnswer after \(data.count) bytes")
                return .failure(.badAnswer)
            }
            Log.line("extension update check: \(asks.count) asked, \(data.count) bytes")
            return .success(answers)
        case .failure(let failure):
            Log.line("extension update check failed: \(failure.code) after \(lookup.received) bytes")
            return .failure(failure)
        }
    }

    fileprivate nonisolated static func session(_ delegate: URLSessionDataDelegate, queue: OperationQueue, seconds: TimeInterval) -> URLSession {
        let setup = URLSessionConfiguration.ephemeral
        setup.httpCookieStorage = nil
        setup.httpShouldSetCookies = false
        setup.httpCookieAcceptPolicy = .never
        setup.urlCredentialStorage = nil
        setup.urlCache = nil
        setup.requestCachePolicy = .reloadIgnoringLocalCacheData
        setup.timeoutIntervalForRequest = 60
        setup.timeoutIntervalForResource = seconds
        // The default agent names this app and the Mac's system build, so the request says only that a Mac asks.
        setup.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)"]
        queue.maxConcurrentOperationCount = 1
        return URLSession(configuration: setup, delegate: delegate, delegateQueue: queue)
    }
}

private final class Lookup: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let endpoint: StoreEndpoint
    private var data = Data()
    private var failure: StoreFailure?
    private var done: CheckedContinuation<Result<Data, StoreFailure>, Never>?
    var received: Int { data.count }

    init(endpoint: StoreEndpoint) {
        self.endpoint = endpoint
    }

    func run(_ url: URL) async -> Result<Data, StoreFailure> {
        guard endpoint.allows(url) else { return .failure(.insecure) }
        let queue = OperationQueue()
        let session = StoreFetch.session(self, queue: queue, seconds: 60)
        return await withCheckedContinuation { done in
            queue.addOperation {
                self.done = done
                session.dataTask(with: url).resume()
            }
        }
    }

    // The store answers a check itself, so an answer that points elsewhere is no answer.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        failure = .insecure
        task.cancel()
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if failure == nil, status != 200 { failure = .status(status) }
        completionHandler(failure == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive some: Data) {
        guard failure == nil else { return }
        guard data.count + some.count <= UpdateAnswers.cap else {
            failure = .tooLarge
            return dataTask.cancel()
        }
        data.append(some)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        session.finishTasksAndInvalidate()
        let result: Result<Data, StoreFailure>
        if let failure {
            result = .failure(failure)
        } else if let error {
            result = .failure((error as? URLError)?.code == .timedOut ? .timedOut : .failed)
        } else {
            result = .success(data)
        }
        done?.resume(returning: result)
        done = nil
    }
}

private final class Download: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let cap = UnpackLimits().bytes
    private let endpoint: StoreEndpoint
    private let file: URL
    private var handle: FileHandle?
    private var head = Data()
    private var failure: StoreFailure?
    private var done: CheckedContinuation<Result<UInt64, StoreFailure>, Never>?
    private(set) var received: UInt64 = 0
    private var total: Int?
    private var reported = -1
    private let report: @Sendable (StoreProgress) -> Void

    init(endpoint: StoreEndpoint, file: URL, report: @escaping @Sendable (StoreProgress) -> Void) {
        self.endpoint = endpoint
        self.file = file
        self.report = report
    }

    // A whole percent with a length, or each 64 KB without one, so a fast download doesn't flood the main actor.
    private func tell() {
        let step = total.map { Int(received) * 100 / max($0, 1) } ?? Int(received) / 65_536
        guard step != reported else { return }
        reported = step
        report(StoreProgress(received: Int(received), total: total))
    }

    func run(_ url: URL) async -> Result<UInt64, StoreFailure> {
        guard endpoint.allows(url), FileManager.default.createFile(atPath: file.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: file) else { return .failure(.failed) }
        self.handle = handle
        let queue = OperationQueue()
        let session = StoreFetch.session(self, queue: queue, seconds: 600)
        return await withCheckedContinuation { done in
            queue.addOperation {
                self.done = done
                session.dataTask(with: url).resume()
            }
        }
    }

    private func stop(_ task: URLSessionTask, _ why: StoreFailure) {
        if failure == nil { failure = why }
        task.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let next = request.url, endpoint.allows(next) else {
            stop(task, .insecure)
            return completionHandler(nil)
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard failure == nil else { return completionHandler(.cancel) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if let refused = StoreEndpoint.failure(status: status) {
            failure = refused
        } else if response.url.map(endpoint.allows) != true {
            failure = .insecure
        } else if response.expectedContentLength > Int64(Self.cap) {
            failure = .tooLarge
        } else if response.expectedContentLength > 0 {
            total = Int(response.expectedContentLength)
        }
        if failure == nil { tell() }
        completionHandler(failure == nil ? .allow : .cancel)
    }

    // A server can send more than it said it would, so the cap counts the bytes as they come.
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        received += UInt64(data.count)
        guard received <= Self.cap else { return stop(dataTask, .tooLarge) }
        if head.count < 4 {
            head.append(data.prefix(4 - head.count))
            if head.count == 4, !StoreEndpoint.packed(head) { return stop(dataTask, .notPacked) }
        }
        do { try handle?.write(contentsOf: data) } catch { stop(dataTask, .failed) }
        tell()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        try? handle?.close()
        handle = nil
        session.finishTasksAndInvalidate()
        let result: Result<UInt64, StoreFailure>
        if let failure {
            result = .failure(failure)
        } else if let error {
            result = .failure((error as? URLError)?.code == .timedOut ? .timedOut : .failed)
        } else if !StoreEndpoint.packed(head) {
            result = .failure(.notPacked)
        } else {
            result = .success(received)
        }
        done?.resume(returning: result)
        done = nil
    }
}
