import Foundation

public struct FailedLoads: Sendable {
    public struct Load: Sendable {
        public let id: UInt64
        public let method: String
        public let url: String
        public let kind: String
        public let main: Bool

        public init(id: UInt64, method: String, url: String, kind: String, main: Bool) {
            self.id = id
            self.method = method
            self.url = url
            self.kind = kind
            self.main = main
        }
    }

    public struct Failure: Sendable {
        public let domain: String
        public let code: Int
        public let text: String

        public init(domain: String, code: Int, text: String) {
            self.domain = domain
            self.code = code
            self.text = text
        }
    }

    public enum Outcome: Equatable, Sendable {
        case status(Int)
        case error(String)
    }

    public struct Entry: Equatable, Sendable {
        public let method: String
        public let url: String
        public let outcome: Outcome
        public let kind: String
        public fileprivate(set) var count: Int
        public fileprivate(set) var at: TimeInterval
    }

    public static let kept = 20
    public static let longest = 2048
    private static let blockedByContentBlocker = 104

    public private(set) var entries: [Entry] = []
    private var awaitingEnd: Set<UInt64> = []
    private var documentSent = false

    public init() {}

    public var awaitsEnd: Bool { !awaitingEnd.isEmpty }

    public static func failing(status: Int) -> Bool { status >= 400 }

    public static func failing(domain: String, code: Int) -> Bool {
        LoadFailure.cause(domain: domain, code: code) != nil && !(domain == "WebKitErrorDomain" && code == blockedByContentBlocker)
    }

    private static func counts(_ load: Load) -> Bool {
        load.kind == "fetch" || load.kind == "xhr" || (load.kind == "document" && load.main)
    }

    public mutating func started(kind: String, main: @autoclosure () -> Bool) {
        guard kind == "document", main() else { return }
        documentSent = true
        entries = []
        awaitingEnd = []
    }

    // A page back from the back-forward cache commits with no document request, so a commit with none since the last one starts over too.
    public mutating func committed() {
        if !documentSent {
            entries = []
            awaitingEnd = []
        }
        documentSent = false
    }

    public mutating func unwatched() {
        awaitingEnd = []
    }

    public mutating func answered(_ load: Load, status: Int, at: TimeInterval) {
        guard Self.failing(status: status), Self.counts(load) else { return }
        awaitingEnd.insert(load.id)
        add(load, .status(status), at: at)
    }

    public mutating func ended(_ load: Load, error: Failure?, at: TimeInterval) {
        guard awaitingEnd.remove(load.id) == nil, let error, Self.failing(domain: error.domain, code: error.code), Self.counts(load) else { return }
        add(load, .error(String(error.text.prefix(300))), at: at)
    }

    private mutating func add(_ load: Load, _ outcome: Outcome, at: TimeInterval) {
        let url = String(load.url.prefix(Self.longest))
        var entry = Entry(method: load.method, url: url, outcome: outcome, kind: load.kind, count: 1, at: at)
        if let same = entries.firstIndex(where: { $0.method == load.method && $0.url == url && $0.outcome == outcome }) {
            entry.count += entries.remove(at: same).count
        }
        entries.append(entry)
        if entries.count > Self.kept { entries.removeFirst(entries.count - Self.kept) }
    }

    public func report(now: TimeInterval) -> JSON {
        .array(entries.reversed().map { entry in
            var row: [String: JSON] = ["method": JSON(entry.method), "url": JSON(entry.url), "kind": JSON(entry.kind),
                                       "count": JSON(entry.count), "ago": JSON(Int(max(0, now - entry.at)))]
            switch entry.outcome {
            case .status(let status): row["status"] = JSON(status)
            case .error(let text): row["error"] = JSON(text)
            }
            return .object(row)
        })
    }
}
