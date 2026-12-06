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

    @Test func responsesEncodeAsOneLine() {
        let ok = ControlResponse.ok(id: 1, result: ["path": "/tmp/a.png", "w": 2560]).encoded()
        #expect(String(decoding: ok, as: UTF8.self) == #"{"id":1,"ok":true,"result":{"path":"/tmp/a.png","w":2560}}"# + "\n")
        let failed = ControlResponse.failed(id: nil, ControlFailure("unknown_verb", "no verb x")).encoded()
        #expect(String(decoding: failed, as: UTF8.self)
            == #"{"error":{"code":"unknown_verb","message":"no verb x"},"id":null,"ok":false}"# + "\n")
    }
}
