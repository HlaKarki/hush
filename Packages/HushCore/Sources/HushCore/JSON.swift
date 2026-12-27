import Foundation

public enum JSON: Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    public subscript(key: String) -> JSON? {
        if case .object(let o) = self { o[key] } else { nil }
    }

    public var string: String? {
        if case .string(let s) = self { s } else { nil }
    }

    public var number: Double? {
        if case .number(let n) = self { n } else { nil }
    }

    public var bool: Bool? {
        if case .bool(let b) = self { b } else { nil }
    }

    public var array: [JSON]? {
        if case .array(let a) = self { a } else { nil }
    }
}

extension JSON: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSON].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

extension JSON: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSON...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSON)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

extension JSON {
    private nonisolated(unsafe) static let dates = ISO8601DateFormatter()

    public struct TooDeep: Error {}
    public struct TooLarge: Error {}

    // Text costs far less to carry than values do, so this many characters count as one value more.
    static let textPerValue = 128

    // A key is also hashed and sorted, and hashing one made of accents takes the square of its length, so long keys cost the most.
    static func cost(ofKey length: Int) -> Int { length * (4 + length / 32) }

    // What a script's answer holds once WebKit has turned it into Foundation values. A kind it can't read goes to `other`, then to its description.
    public init(any value: Any?, within levels: Int, upTo size: Int, other: (Any) -> JSON? = { _ in nil }) throws {
        guard size > 0 else { throw TooLarge() }
        var left = min(size - 1, .max / Self.textPerValue) * Self.textPerValue
        try self.init(any: value, within: levels, left: &left, other: other)
    }

    private init(any value: Any?, within levels: Int, left: inout Int, other: (Any) -> JSON?) throws {
        func spend(_ cost: Int) throws {
            left -= cost
            guard left >= 0 else { throw TooLarge() }
        }
        switch value {
        case nil, is NSNull: self = .null
        case let number as NSNumber:
            // JSON has no NaN or infinity and one of them fails the whole reply, so it reads as null the way JSON.stringify writes it.
            self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : number.doubleValue.isFinite ? .number(number.doubleValue) : .null
        case let string as NSString:
            try spend(string.length)
            self = .string(Self.copied(string))
        case let date as Date:
            try spend(Self.textPerValue)
            self = date.timeIntervalSince1970.isFinite ? .string(Self.dates.string(from: date)) : .null
        // A cast to a Swift container copies it whole and hashes its keys, so spend the size of the Foundation one before reading any of it.
        case let array as NSArray:
            guard levels > 0 else { throw TooDeep() }
            try spend(array.count * Self.textPerValue)
            self = .array(try array.map { try JSON(any: $0, within: levels - 1, left: &left, other: other) })
        case let object as NSDictionary:
            guard levels > 0 else { throw TooDeep() }
            try spend(object.count * Self.textPerValue)
            // Foundation hashes only 96 characters of a long key and a lookup among keys that differ elsewhere walks them all, so take each value along with its key.
            var names: [Any] = [], values: [Any] = []
            object.enumerateKeysAndObjects { name, value, _ in
                names.append(name)
                values.append(value)
            }
            guard let keys = names as? [NSString] else { fallthrough }
            for key in keys { try spend(Self.cost(ofKey: key.length)) }
            var fields = [String: JSON](minimumCapacity: keys.count)
            for (key, value) in zip(keys, values) { fields[Self.copied(key)] = try JSON(any: value, within: levels - 1, left: &left, other: other) }
            self = .object(fields)
        default: self = other(value!) ?? .string(String(describing: value!))
        }
    }

    // A bridged string transcodes a character at a time each time it is hashed, compared or written, so take the text over once.
    private static func copied(_ string: NSString) -> String {
        let units = [unichar](unsafeUninitializedCapacity: string.length) { buffer, count in
            count = buffer.count
            if let start = buffer.baseAddress { string.getCharacters(start, range: NSRange(location: 0, length: count)) }
        }
        return String(decoding: units, as: UTF16.self)
    }

    public var foundation: Any {
        switch self {
        case .null: NSNull()
        case .bool(let bool): bool
        case .number(let number): number
        case .string(let string): string
        case .array(let array): array.map(\.foundation)
        case .object(let object): object.mapValues(\.foundation)
        }
    }

    public init(_ value: String?) { self = value.map(JSON.string) ?? .null }
    public init(_ value: Double) { self = .number(value) }
    public init(_ value: Int) { self = .number(Double(value)) }
    public init(_ value: Bool) { self = .bool(value) }
}
