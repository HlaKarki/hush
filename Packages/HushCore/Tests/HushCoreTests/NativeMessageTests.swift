import Foundation
import Testing
import HushCore

@Suite struct NativeMessageTests {
    private func read(_ text: String) -> Any? { NativeMessage.read(Data(text.utf8)) }

    @Test func aMessageIsAnyJSONValue() {
        #expect(read(#"{"ok":true}"#) as? [String: Bool] == ["ok": true])
        #expect(read(#""[[[""#) as? String == "[[[")
        #expect(read("7") as? Int == 7)
        #expect(read("{") == nil)
    }

    @Test(arguments: [("[", "]"), (#"{"k":"#, "}")])
    func aMessageNestedPastTheLimitIsNotRead(open: String, close: String) {
        func message(_ depth: Int) -> String { String(repeating: open, count: depth) + "0" + String(repeating: close, count: depth) }
        #expect(read(message(NativeMessage.maxDepth)) != nil)
        #expect(read(message(NativeMessage.maxDepth + 1)) == nil)
    }
}
