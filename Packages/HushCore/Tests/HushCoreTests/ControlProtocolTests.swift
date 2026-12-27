import Foundation
import Testing
import HushCore

@Suite struct LineBufferTests {
    @Test func requestSplitAcrossReadsComesOutOnceWhole() {
        var buffer = LineBuffer()
        #expect(buffer.append(Data(#"{"id":1,"ve"#.utf8)).isEmpty)
        let lines = buffer.append(Data(#"rb":"ping"}"#.utf8) + Data("\n".utf8))
        #expect(lines.map { String(decoding: $0, as: UTF8.self) } == [#"{"id":1,"verb":"ping"}"#])
    }

    @Test func twoRequestsInOneReadComeOutAsTwo() {
        var buffer = LineBuffer()
        let lines = buffer.append(Data("a\n\nb\nc".utf8))
        #expect(lines.map { String(decoding: $0, as: UTF8.self) } == ["a", "b"])
        #expect(buffer.append(Data("\n".utf8)).map { String(decoding: $0, as: UTF8.self) } == ["c"])
    }

    @Test func lineWithoutNewlinePastTheLimitOverflows() {
        var buffer = LineBuffer(limit: 8)
        _ = buffer.append(Data("12345".utf8))
        #expect(!buffer.overflowed)
        _ = buffer.append(Data("6789".utf8))
        #expect(buffer.overflowed)
    }
}

@Suite struct ControlCodecTests {
    @Test func requestKeepsArgTypes() {
        let line = Data(#"{"id":7,"verb":"debug.key","args":{"key":"l","modifiers":["cmd"],"repeat":2,"up":true}}"#.utf8)
        #expect(ControlCodec.decode(line) == .request(ControlRequest(
            id: 7, verb: "debug.key", args: ["key": "l", "modifiers": ["cmd"], "repeat": 2, "up": true])))
    }

    @Test func malformedLineAnswersBadRequestWithItsId() {
        guard case .rejected(let response) = ControlCodec.decode(Data(#"{"id":3,"args":{}}"#.utf8)),
              case .failed(let id, let failure) = response else {
            Issue.record("expected a bad_request response")
            return
        }
        #expect(id == 3)
        #expect(failure.code == "bad_request")
    }

    // One level past the limit still decodes on this stack, so a missing check fails a test instead of ending the run.
    @Test(arguments: [("[", "]"), (#"{"k":"#, "}"), (#"[{"k":"#, "}]")])
    func aLineAtTheLimitDecodesAndOnePastItIsRefused(open: String, close: String) {
        let width = open.count { "[{".contains($0) }
        func line(depth: Int) -> Data {
            let inner = depth - 2
            let text = String(repeating: open, count: inner / width) + (inner % width == 0 ? "0" : "[0]") + String(repeating: close, count: inner / width)
            return Data(#"{"id":9,"verb":"wk.js","args":{"a":\#(text)}}"#.utf8)
        }
        guard case .request(let request) = ControlCodec.decode(line(depth: ControlCodec.maxDepth)) else {
            Issue.record("expected a request at the limit")
            return
        }
        #expect(request.id == 9)
        let (id, code) = rejection(line(depth: ControlCodec.maxDepth + 1))
        #expect(id == 9)
        #expect(code == "bad_request")
    }

    @Test func bracketsInsideStringsAreNotDepth() {
        let brackets = String(repeating: "[{", count: 200)
        for text in [brackets, #"\""# + brackets, #"\\\""# + brackets] {
            guard case .request(let request) = ControlCodec.decode(Data(#"{"id":1,"verb":"x","args":{"a":"\#(text)"}}"#.utf8)) else {
                Issue.record("expected a request for \(text.prefix(6))")
                continue
            }
            #expect(request.args["a"]?.string?.hasSuffix(brackets) == true)
        }
        #expect(JSONNesting.depth(Data(#"["\\",["\"[[[",[]]]"#.utf8)) == 3)
    }

    @Test func depthIsTheDeepestLevelReached() {
        func depth(_ text: String) -> Int { JSONNesting.depth(Data(text.utf8)) }
        #expect(depth("") == 0)
        #expect(depth("7") == 0)
        #expect(depth("[[],[[]],{}]") == 3)
        #expect(depth(String(repeating: "[", count: 100_000)) == 100_000)
        #expect(depth(String(repeating: #"{"a":"#, count: 5000)) == 5000)
        #expect(depth(String(repeating: #"[{"a":"#, count: 5000)) == 10_000)
        #expect(depth("]]]][[") == 2)
        #expect(JSONNesting.depth(Data("xx[[1]]".utf8).dropFirst(2)) == 2)
    }

    @Test func aRefusedLineKeepsAnIdItsTopLevelHolds() {
        let deep = String(repeating: "[", count: 5000) + String(repeating: "]", count: 5000)
        func refused(_ text: String) -> Int? { rejection(Data(text.utf8)).id }
        #expect(refused(#"{"id":4,"verb":"x","args":{"id":5,"a":\#(deep)}}"#) == 4)
        #expect(refused(#"{"args":{"id":5,"a":\#(deep)},"verb":"\"id\":6","id":4}"#) == 4)
        #expect(refused(#"{"verb":"x","args":{"id":5,"a":\#(deep)}}"#) == nil)
        #expect(refused(#"{"id":\#(deep)}"#) == nil)
        #expect(refused(String(repeating: "[", count: 5000)) == nil)
        #expect(refused(#"{"id":1e300,"verb":"x"}"#) == nil)
    }

    // The decoder reads UTF-16 too, where half of a letter can look like a quote and hide the brackets behind it.
    @Test func aLineInUTF16IsRefused() {
        let (id, code) = rejection(#"{"id":1,"verb":"x"}"#.data(using: .utf16LittleEndian)!)
        #expect(id == nil)
        #expect(code == "bad_request")
    }

    private func rejection(_ line: Data) -> (id: Int?, code: String?) {
        guard case .rejected(.failed(let id, let failure)) = ControlCodec.decode(line) else { return (nil, nil) }
        return (id, failure.code)
    }

    @Test func anAnswersReplyStaysInsideTheWiresDepth() throws {
        func nested(_ depth: Int) -> Any { (1..<depth).reduce([1] as Any) { inner, _ in ["a": inner] } }
        let deepest = try ControlCodec.answer(nested(ControlCodec.maxDepth - 1))
        #expect(JSONNesting.depth(ControlResponse.ok(id: 1, result: deepest).encoded()) == ControlCodec.maxDepth)
        #expect(throws: ControlCodec.tooDeep) { try ControlCodec.answer(nested(ControlCodec.maxDepth)) }
        #expect(ControlCodec.tooDeep.code == "too_deep")
        #expect(try ControlCodec.answer([Data()], other: { _ in "handled" }) == ["handled"])
    }

    @Test func anAnswerPastItsSizeIsRefusedByName() throws {
        let shared = (0..<30).reduce(NSDictionary()) { inner, _ in ["a": inner, "b": inner] }
        #expect(throws: ControlCodec.tooLarge) { try ControlCodec.answer(shared) }
        #expect(ControlCodec.tooLarge.code == "too_large")
        #expect(try ControlCodec.answer([Any](repeating: 1, count: ControlCodec.maxAnswer - 1)).array?.count == ControlCodec.maxAnswer - 1)
        #expect(throws: ControlCodec.tooLarge) { try ControlCodec.answer([Any](repeating: 1, count: ControlCodec.maxAnswer)) }
    }

    @Test func aReplyThatCannotEncodeStillAnswersItsRequest() throws {
        let reply = ControlResponse.ok(id: 7, result: ["n": .number(.nan)]).encoded()
        #expect(reply == ControlResponse.failed(id: 7, ControlCodec.badReply).encoded())
        let sent = try JSONDecoder().decode(JSON.self, from: reply)
        #expect(sent["id"] == 7)
        #expect(sent["error"]?["code"] == "bad_reply")
        #expect(ControlCodec.line(["n": .number(.infinity)]) == nil)
    }

    @Test func responsesEncodeAsOneLine() {
        let ok = ControlResponse.ok(id: 1, result: ["path": "/tmp/a.png", "w": 2560]).encoded()
        #expect(String(decoding: ok, as: UTF8.self) == #"{"id":1,"ok":true,"result":{"path":"/tmp/a.png","w":2560}}"# + "\n")
        let failed = ControlResponse.failed(id: nil, ControlFailure("unknown_verb", "no verb x")).encoded()
        #expect(String(decoding: failed, as: UTF8.self)
            == #"{"error":{"code":"unknown_verb","message":"no verb x"},"id":null,"ok":false}"# + "\n")
    }
}
