import Foundation
import Testing
@testable import HushCore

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
        #expect(try JSON(any: [text: 1], within: 1, upTo: 12) == .object([text: 1]))
        #expect(throws: JSON.TooLarge.self) { try JSON(any: [text: 1], within: 1, upTo: 11) }
    }

    @Test func aSharedValueCostsItsSizeEachTimeItShows() throws {
        func shared(_ levels: Int) -> Any { (0..<levels).reduce([String: Any]() as Any) { inner, _ in ["a": inner, "b": inner] } }
        #expect(throws: Never.self) { try JSON(any: shared(4), within: 5, upTo: 31) }
        #expect(throws: JSON.TooLarge.self) { try JSON(any: shared(4), within: 5, upTo: 30) }
        let text = String(repeating: "a", count: 10 * JSON.textPerValue)
        #expect(throws: JSON.TooLarge.self) { try JSON(any: [text, text, text], within: 1, upTo: 33) }
    }

    @Test func aWideValueIsCountedBeforeItIsRead() throws {
        #expect(try JSON(any: ["a": 1, "b": 2], within: 1, upTo: 3) == ["a": 1, "b": 2])
        #expect(throws: JSON.TooLarge.self) { try JSON(any: ["a": 1, "b": 2], within: 1, upTo: 2) }
        let list = NSMutableArray(), object = NSMutableDictionary()
        for _ in 0..<1_000_000 { list.add(list) }
        for key in 0..<300_000 { object["\(key)"] = object }
        defer {
            list.removeAllObjects()
            object.removeAllObjects()
        }
        let took = ContinuousClock().measure {
            #expect(throws: JSON.TooLarge.self) { try JSON(any: list, within: 63, upTo: 200_000) }
            #expect(throws: JSON.TooLarge.self) { try JSON(any: object, within: 63, upTo: 200_000) }
        }
        #expect(took < .milliseconds(500))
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
