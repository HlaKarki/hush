import Foundation
import Testing
@testable import HushCore

@Suite struct JSONBridgeTests {
    @Test func foundationValuesReadAsTheirJSONKind() throws {
        let value: [String: Any] = ["n": 2.5, "b": true, "s": "x", "z": NSNull(), "list": [1, "a"], "date": Date(timeIntervalSince1970: 0)]
        let json = try JSON(any: value, within: 2)
        #expect(json["n"] == .number(2.5))
        #expect(json["b"] == .bool(true))
        #expect(json["s"] == .string("x"))
        #expect(json["z"] == .null)
        #expect(json["list"] == .array([.number(1), .string("a")]))
        #expect(json["date"] == .string("1970-01-01T00:00:00Z"))
    }

    @Test func aNumberZeroOrOneStaysANumber() throws {
        #expect(try JSON(any: NSNumber(value: 1), within: 0) == .number(1))
        #expect(try JSON(any: NSNumber(value: false), within: 0) == .bool(false))
    }

    @Test func anUnknownKindGoesToTheCallerOrItsDescription() throws {
        struct Odd: CustomStringConvertible { var description: String { "odd" } }
        #expect(try JSON(any: Odd(), within: 0) == .string("odd"))
        #expect(try JSON(any: Odd(), within: 0, other: { _ in "handled" }) == .string("handled"))
        #expect(try JSON(any: [["a": Odd()]], within: 2, other: { _ in "handled" }) == [["a": "handled"]])
    }

    @Test func foundationRoundTripsTheKinds() throws {
        let json: JSON = ["a": [1, true, "s", nil]]
        #expect(try JSON(any: json.foundation, within: 2) == json)
    }

    @Test func aValueNestedPastTheLimitIsRefused() throws {
        #expect(try JSON(any: [Any](), within: 1) == [])
        #expect(throws: JSON.TooDeep.self) { try JSON(any: [Any](), within: 0) }
        #expect(throws: JSON.TooDeep.self) { try JSON(any: [String: Any](), within: 0) }
        // The deepest branch decides, wherever it sits.
        let mixed: [String: Any] = ["a": 1, "b": [[String: Any](), ["c": [2]]] as [Any]]
        #expect(try JSON(any: mixed, within: 4) == ["a": 1, "b": [[:], ["c": [2]]]])
        #expect(throws: JSON.TooDeep.self) { try JSON(any: mixed, within: 3) }
    }

    @Test func aValueThatHoldsItselfIsRefused() {
        let list = NSMutableArray(), object = NSMutableDictionary()
        list.add(list)
        object["self"] = object
        defer {
            list.removeAllObjects()
            object.removeAllObjects()
        }
        #expect(throws: JSON.TooDeep.self) { try JSON(any: list, within: 63) }
        #expect(throws: JSON.TooDeep.self) { try JSON(any: object, within: 63) }
    }
}
