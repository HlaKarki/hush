import Foundation
import Testing
@testable import HushCore

@Suite struct JSONWriterTests {
    // JSONEncoder is the reference for everything but the order of keys, so no value here has two.
    @Test(arguments: [
        nil, true, false, 0, -0.0, 1, -1.5, 0.1, 1e15, 1e16, 1e21, 1e-7, 5e-324, .number(.greatestFiniteMagnitude), 9_007_199_254_740_993, 123456789.125,
        "", "a/b", "\"\\", "é\u{1F600}\u{2028}\u{7F}", [], [:], [1, [], ["a": [nil, "x"]]], ["k\"\n": "v"],
    ] as [JSON])
    func writesWhatJSONEncoderWrites(_ value: JSON) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        #expect(String(decoding: try #require(JSONWriter(value)).bytes, as: UTF8.self) == String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    @Test func everyControlCharacterIsEscaped() throws {
        let text = String(String.UnicodeScalarView((0..<0x20).map { Unicode.Scalar(UInt8($0)) }))
        let encoder = JSONEncoder()
        #expect(Data(try #require(JSONWriter(.string(text))).bytes) == (try encoder.encode(text)))
    }

    @Test func keysSortByTheirBytes() throws {
        let line = String(decoding: try #require(JSONWriter(["é": 1, "b": 2, "a10": 3, "a2": 4, "": 5, "a": 6, "B": 7])).bytes, as: UTF8.self)
        #expect(line == #"{"":5,"B":7,"a":6,"a10":3,"a2":4,"b":2,"é":1}"#)
    }

    @Test func aNumberWithNoJSONFormIsRefusedAnywhere() {
        #expect(JSONWriter(["a": [1, .number(.nan)]]) == nil)
        #expect(JSONWriter(.number(-.infinity)) == nil)
    }
}
