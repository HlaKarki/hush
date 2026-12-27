import Foundation
import Testing
@testable import HushCore

private final class WatchedList: NSArray, @unchecked Sendable {
    static let size = 50
    var reads = 0
    override var count: Int { Self.size }
    override func object(at index: Int) -> Any {
        reads += 1
        return NSNull()
    }
}

private final class WatchedText: NSString, @unchecked Sendable {
    static let size = 10 * JSON.textPerValue
    var reads = 0
    override var length: Int { Self.size }
    override func character(at index: Int) -> unichar {
        reads += 1
        return 0x61
    }
    override func copy(with zone: NSZone? = nil) -> Any { self }
}

private final class WatchedObject: NSDictionary, @unchecked Sendable {
    static let size = 50
    var keys: [NSString] = (0..<size).map { "\($0)" as NSString }
    var value: Any = NSNull()
    var walks = 0, lookups = 0
    convenience init(keys: [NSString], value: Any) {
        self.init()
        self.keys = keys
        self.value = value
    }
    override var count: Int { keys.count }
    override func keyEnumerator() -> NSEnumerator {
        walks += 1
        return (keys as NSArray).objectEnumerator()
    }
    override func object(forKey key: Any) -> Any? {
        lookups += 1
        return value
    }
    override func enumerateKeysAndObjects(_ block: (Any, Any, UnsafeMutablePointer<ObjCBool>) -> Void) {
        walks += 1
        var stop: ObjCBool = false
        for key in keys where !stop.boolValue { block(key, value, &stop) }
    }
}

@Suite struct JSONBridgeTests {
    @Test func foundationValuesReadAsTheirJSONKind() throws {
        let value: [String: Any] = ["n": 2.5, "b": true, "s": "x", "z": NSNull(), "list": [1, "a"], "date": Date(timeIntervalSince1970: 0)]
        let json = try JSON(any: value, within: 2, upTo: 100)
        #expect(json["n"] == .number(2.5))
        #expect(json["b"] == .bool(true))
        #expect(json["s"] == .string("x"))
        #expect(json["z"] == .null)
        #expect(json["list"] == .array([.number(1), .string("a")]))
        #expect(json["date"] == .string("1970-01-01T00:00:00Z"))
    }

    @Test func aNumberZeroOrOneStaysANumber() throws {
        #expect(try JSON(any: NSNumber(value: 1), within: 0, upTo: 100) == .number(1))
        #expect(try JSON(any: NSNumber(value: false), within: 0, upTo: 100) == .bool(false))
    }

    @Test func aNumberJSONCannotHoldBecomesNull() throws {
        #expect(try JSON(any: [Double.nan, Double.infinity, -Double.infinity, 1], within: 1, upTo: 100) == [nil, nil, nil, 1])
        #expect(try JSON(any: Double.nan, within: 0, upTo: 100) == .null)
        #expect(try JSON(any: ["a": Double.nan], within: 1, upTo: 100) == ["a": nil])
    }

    @Test func aDateWithNoTimeBecomesNull() throws {
        #expect(try JSON(any: Date(timeIntervalSince1970: .nan), within: 0, upTo: 100) == .null)
    }

    @Test func anUnknownKindGoesToTheCallerOrItsDescription() throws {
        struct Odd: CustomStringConvertible { var description: String { "odd" } }
        #expect(try JSON(any: Odd(), within: 0, upTo: 100) == .string("odd"))
        #expect(try JSON(any: Odd(), within: 0, upTo: 100, other: { _ in "handled" }) == .string("handled"))
        #expect(try JSON(any: [["a": Odd()]], within: 2, upTo: 100, other: { _ in "handled" }) == [["a": "handled"]])
    }

    @Test func foundationRoundTripsTheKinds() throws {
        let json: JSON = ["a": [1, true, "s", nil]]
        #expect(try JSON(any: json.foundation, within: 2, upTo: 100) == json)
    }

    @Test func aValueNestedPastTheLimitIsRefused() throws {
        #expect(try JSON(any: [Any](), within: 1, upTo: 100) == [])
        #expect(throws: JSON.TooDeep.self) { try JSON(any: [Any](), within: 0, upTo: 100) }
        #expect(throws: JSON.TooDeep.self) { try JSON(any: [String: Any](), within: 0, upTo: 100) }
        // The deepest branch decides, wherever it sits.
        let mixed: [String: Any] = ["a": 1, "b": [[String: Any](), ["c": [2]]] as [Any]]
        #expect(try JSON(any: mixed, within: 4, upTo: 100) == ["a": 1, "b": [[:], ["c": [2]]]])
        #expect(throws: JSON.TooDeep.self) { try JSON(any: mixed, within: 3, upTo: 100) }
    }

    @Test func aValuePastItsSizeIsRefused() throws {
        #expect(try JSON(any: [1, 2, 3], within: 1, upTo: 4) == [1, 2, 3])
        #expect(throws: JSON.TooLarge.self) { try JSON(any: [1, 2, 3], within: 1, upTo: 3) }
        #expect(throws: JSON.TooLarge.self) { try JSON(any: 1, within: 1, upTo: 0) }
        let text = String(repeating: "a", count: 10 * JSON.textPerValue)
        #expect(try JSON(any: text, within: 0, upTo: 11) == .string(text))
        #expect(throws: JSON.TooLarge.self) { try JSON(any: text, within: 0, upTo: 10) }
        // Short text adds up too, so 128 strings of one character cost one value more.
        let short = [String](repeating: "a", count: JSON.textPerValue)
        #expect(throws: Never.self) { try JSON(any: short, within: 1, upTo: short.count + 2) }
        #expect(throws: JSON.TooLarge.self) { try JSON(any: short, within: 1, upTo: short.count + 1) }
    }

    @Test func aKeyCostsMoreThanTheSameText() throws {
        let key = String(repeating: "a", count: JSON.textPerValue), cost = 2 + JSON.cost(ofKey: key.count) / JSON.textPerValue
        #expect(cost > 3)
        #expect(try JSON(any: [key: 1], within: 1, upTo: cost) == .object([key: 1]))
        #expect(throws: JSON.TooLarge.self) { try JSON(any: [key: 1], within: 1, upTo: cost - 1) }
        #expect(JSON.cost(ofKey: 2000) > 10 * JSON.cost(ofKey: 200))
        let ordinary = Dictionary(uniqueKeysWithValues: (0..<10_000).map { (String(repeating: "k", count: 35) + "\(10_000 + $0)", 1) })
        #expect(try JSON(any: ordinary, within: 1, upTo: ControlCodec.maxAnswer / 3)["\(String(repeating: "k", count: 35))10007"] == 1)
    }

    @Test func textReadsWholeInAnyScript() throws {
        for text in ["", "a", "é", "e\u{301}", "\u{1F600}", "中\u{0}\n"] {
            #expect(try JSON(any: NSString(string: text), within: 0, upTo: 100) == .string(text))
            #expect(try JSON(any: [text: text] as NSDictionary, within: 1, upTo: 100) == .object([text: .string(text)]))
        }
        // JavaScript text can end in half a pair, which no UTF-8 holds.
        #expect(try JSON(any: NSString(characters: [0x61, 0xD83D], length: 2), within: 0, upTo: 100) == "a\u{FFFD}")
    }

    @Test func aSharedValueCostsItsSizeEachTimeItShows() throws {
        func shared(_ levels: Int) -> Any { (0..<levels).reduce([String: Any]() as Any) { inner, _ in ["a": inner, "b": inner] } }
        // 31 objects, and one value more for the text of their 30 keys.
        #expect(throws: Never.self) { try JSON(any: shared(4), within: 5, upTo: 32) }
        #expect(throws: JSON.TooLarge.self) { try JSON(any: shared(4), within: 5, upTo: 31) }
        let text = String(repeating: "a", count: 10 * JSON.textPerValue)
        #expect(throws: JSON.TooLarge.self) { try JSON(any: [text, text, text], within: 1, upTo: 33) }
    }

    @Test func aWideValueIsCountedBeforeItIsRead() throws {
        let list = WatchedList(), object = WatchedObject(), text = WatchedText()
        #expect(throws: JSON.TooLarge.self) { try JSON(any: list, within: 63, upTo: WatchedList.size) }
        #expect(throws: JSON.TooLarge.self) { try JSON(any: object, within: 63, upTo: WatchedObject.size) }
        #expect(throws: JSON.TooLarge.self) { try JSON(any: text, within: 63, upTo: WatchedText.size / JSON.textPerValue) }
        #expect(list.reads == 0)
        #expect(object.walks == 0)
        #expect(object.lookups == 0)
        #expect(text.reads == 0)
        // One more value of budget lets each be read, so the zeros above are not a watch that never sees a thing.
        #expect(throws: Never.self) { try JSON(any: list, within: 63, upTo: WatchedList.size + 1) }
        #expect(throws: Never.self) { try JSON(any: text, within: 63, upTo: WatchedText.size / JSON.textPerValue + 1) }
        #expect(list.reads > 0 && text.reads > 0)
    }

    @Test func aLongKeyIsMeasuredBeforeItIsRead() {
        let key = WatchedText(), value = WatchedList(), object = WatchedObject(keys: [key], value: value)
        let cost = 2 + JSON.cost(ofKey: WatchedText.size) / JSON.textPerValue
        #expect(throws: JSON.TooLarge.self) { try JSON(any: object, within: 63, upTo: cost - 1) }
        #expect(key.reads == 0)
        #expect(value.reads == 0)
        #expect(throws: Never.self) { try JSON(any: object, within: 63, upTo: cost + WatchedList.size) }
        #expect(key.reads > 0 && value.reads > 0)
    }

    // A long CFString hashes only 96 of its characters, so a lookup among keys that differ elsewhere walks them all.
    @Test func keysThatHashAlikeAreNeverLookedUp() throws {
        let watched = WatchedObject()
        #expect(throws: Never.self) { try JSON(any: watched, within: 1, upTo: 100) }
        #expect(watched.walks == 1)
        #expect(watched.lookups == 0)

        let keys = (0..<8000).map { index in
            var units = [unichar](repeating: 0x61, count: 97)
            units[64] = unichar(0x100 + index)
            return NSString(characters: units, length: units.count)
        }
        let object = NSDictionary(objects: keys, forKeys: keys)
        let took = try ContinuousClock().measure { _ = try JSON(any: object, within: 1, upTo: ControlCodec.maxAnswer) }
        #expect(took < .milliseconds(500))
    }

    @Test func aDateCostsTwoValues() throws {
        let dates = [Date](repeating: Date(timeIntervalSince1970: 0), count: 10)
        #expect(throws: Never.self) { try JSON(any: dates, within: 1, upTo: 21) }
        #expect(throws: JSON.TooLarge.self) { try JSON(any: dates, within: 1, upTo: 20) }
    }

    @Test func aValueThatHoldsItselfIsRefused() {
        let list = NSMutableArray(), object = NSMutableDictionary()
        list.add(list)
        object["self"] = object
        defer {
            list.removeAllObjects()
            object.removeAllObjects()
        }
        #expect(throws: JSON.TooDeep.self) { try JSON(any: list, within: 63, upTo: 100) }
        #expect(throws: JSON.TooDeep.self) { try JSON(any: object, within: 63, upTo: 100) }
    }
}
