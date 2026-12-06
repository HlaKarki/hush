import Foundation
import Testing
@testable import HushCore

@Suite struct JSONBridgeTests {
    @Test func foundationValuesReadAsTheirJSONKind() {
        let value: [String: Any] = ["n": 2.5, "b": true, "s": "x", "z": NSNull(), "list": [1, "a"], "date": Date(timeIntervalSince1970: 0)]
        let json = JSON(any: value)
        #expect(json["n"] == .number(2.5))
        #expect(json["b"] == .bool(true))
        #expect(json["s"] == .string("x"))
        #expect(json["z"] == .null)
        #expect(json["list"] == .array([.number(1), .string("a")]))
        #expect(json["date"] == .string("1970-01-01T00:00:00Z"))
    }

    @Test func aNumberZeroOrOneStaysANumber() {
        #expect(JSON(any: NSNumber(value: 1)) == .number(1))
        #expect(JSON(any: NSNumber(value: false)) == .bool(false))
    }

    @Test func anUnknownKindGoesToTheCallerOrItsDescription() {
        struct Odd: CustomStringConvertible { var description: String { "odd" } }
        #expect(JSON(any: Odd()) == .string("odd"))
        #expect(JSON(any: Odd(), other: { _ in "handled" }) == .string("handled"))
    }

    @Test func foundationRoundTripsTheKinds() {
        let json: JSON = ["a": [1, true, "s", nil]]
        #expect(JSON(any: json.foundation) == json)
    }
}
