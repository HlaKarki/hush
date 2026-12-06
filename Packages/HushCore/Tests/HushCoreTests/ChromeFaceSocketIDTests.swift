import Foundation
import Testing
@testable import HushCore

@Suite struct ChromeFaceSocketIDTests {
    @Test func aSocketIDIsAWholeNumberAndNeverABoolean() throws {
        let read = try #require(try JSONSerialization.jsonObject(with: Data(#"{"n": 7, "f": 7.5, "s": "7", "t": true, "o": false, "z": null, "w": 7.0}"#.utf8)) as? [String: Any])
        #expect(ChromeFace.socketID(read["n"]) == 7)
        #expect(ChromeFace.socketID(read["w"]) == 7)
        for key in ["f", "s", "t", "o", "z", "missing"] {
            #expect(ChromeFace.socketID(read[key]) == nil, "\(key)")
        }
    }
}
