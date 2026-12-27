import Foundation

// The control socket speaks one JSON object per line in each direction.

public enum ControlProtocol {
    public static let versions = [2]

    // A client opens with hello and the versions it speaks, so an old hush-agent fails there instead of mid-task.
    public static func negotiate(_ offered: [Int]) -> Int? {
        Set(offered).intersection(versions).max()
    }
}

public struct ControlRequest: Sendable, Equatable, Codable {
    public var id: Int
    public var verb: String
    public var args: [String: JSON]

    public init(id: Int, verb: String, args: [String: JSON] = [:]) {
        self.id = id
        self.verb = verb
        self.args = args
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        verb = try c.decode(String.self, forKey: .verb)
        args = try c.decodeIfPresent([String: JSON].self, forKey: .args) ?? [:]
    }
}

public struct ControlFailure: Error, Sendable, Equatable {
    public var code: String
    public var message: String

    public init(_ code: String, _ message: String) {
        self.code = code
        self.message = message
    }
}

public enum ControlResponse: Sendable, Equatable {
    case ok(id: Int?, result: JSON)
    case failed(id: Int?, ControlFailure)

    public func encoded() -> Data {
        switch self {
        case .ok(let id, let result):
            return ControlCodec.line(["id": Self.json(id), "ok": true, "result": result]) ?? Self.failed(id: id, ControlCodec.badReply).encoded()
        case .failed(let id, let failure):
            // Text and a whole number always encode, so an error reply is never empty.
            return ControlCodec.line(["id": Self.json(id), "ok": false,
                                      "error": ["code": .string(failure.code), "message": .string(failure.message)]]) ?? Data()
        }
    }

    private static func json(_ id: Int?) -> JSON {
        id.map { .number(Double($0)) } ?? .null
    }
}

public enum Decoded: Sendable, Equatable {
    case request(ControlRequest)
    case rejected(ControlResponse)
}

public enum ControlCodec {
    // One JSON line of the wire format, replies and pushed events alike. A NaN or infinite number can't be written, so it gives nil.
    public static func line(_ object: JSON) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var data = try? encoder.encode(object) else { return nil }
        data.append(0x0A)
        return data
    }

    public static let badReply = ControlFailure("bad_reply", "Hush couldn't write its answer as JSON")

    // A script may hand its page a value of any depth, and decoding this many levels takes about a third of a queue's stack.
    public static let maxDepth = 64

    public static let tooDeep = ControlFailure("too_deep", "the page's answer nests more than \(maxDepth - 1) levels deep or holds itself, so return only the part you need")

    // A value a page shares is written out at each place it shows and nothing after this caps the reply, so this bounds the time Hush spends on an answer once WebKit hands it over.
    public static let maxAnswer = 200_000

    public static let tooLarge = ControlFailure("too_large", "the page's answer holds more than \(maxAnswer) values or \(maxAnswer * JSON.textPerValue / 1_000_000) million characters, so return only the part you need")

    // The reply's own object goes around the answer, so the answer gets one level less than the line.
    public static func answer(_ value: Any?, other: (Any) -> JSON? = { _ in nil }) throws(ControlFailure) -> JSON {
        do { return try JSON(any: value, within: maxDepth - 1, upTo: maxAnswer, other: other) } catch {
            throw error is JSON.TooLarge ? tooLarge : tooDeep
        }
    }

    // A bad line still gets an answer, so a client bug shows up as an error instead of a hang.
    public static func decode(_ line: Data) -> Decoded {
        guard JSONNesting.fits(line, within: maxDepth) else {
            return rejected(line, "expected one line of UTF-8 JSON, nested at most \(maxDepth) levels deep")
        }
        do {
            return .request(try JSONDecoder().decode(ControlRequest.self, from: line))
        } catch {
            return rejected(line, "expected {id, verb, args}: \(error)")
        }
    }

    private struct Head: Decodable { let id: Int? }

    private static func rejected(_ line: Data, _ why: String) -> Decoded {
        let head = JSONNesting.topLevel(line).flatMap { try? JSONDecoder().decode(Head.self, from: $0) }
        return .rejected(.failed(id: head?.id, ControlFailure("bad_request", why)))
    }
}

public struct LineBuffer: Sendable {
    public static let defaultLimit = 1 << 20

    private var pending = Data()
    private var scanned = 0
    private let limit: Int

    public init(limit: Int = LineBuffer.defaultLimit) {
        self.limit = limit
    }

    // True once a line grew past the limit without a newline, so the caller should drop the connection.
    public private(set) var overflowed = false

    // Reads split and merge lines freely and a message can be megabytes, so each read scans only its new bytes.
    public mutating func append(_ chunk: Data) -> [Data] {
        pending.append(chunk)
        var lines: [Data] = []
        var start = pending.startIndex
        var from = pending.startIndex + scanned
        while let end = pending[from...].firstIndex(of: 0x0A) {
            if end > start { lines.append(Data(pending[start..<end])) }
            start = end + 1
            from = start
        }
        if start > pending.startIndex { pending = Data(pending[start...]) }
        scanned = pending.count
        if pending.count > limit { overflowed = true }
        return lines
    }
}
