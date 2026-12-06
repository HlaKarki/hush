import Testing
@testable import HushCore

@Suite struct LogCapTests {
    @Test func theCapGivesItsLinesThenNone() {
        var cap = LogCap(3)
        #expect([cap.take(), cap.take(), cap.take(), cap.take(), cap.take()] == [.line, .line, .last, nil, nil])
    }

    @Test func aCapOfOneEndsAtItsFirstLine() {
        var cap = LogCap(1)
        #expect([cap.take(), cap.take()] == [.last, nil])
    }

    @Test func sayLogsItsLineAndThenTheLastLineOnceAtTheCap() {
        var cap = LogCap(2)
        var logged: [String] = []
        let results = (0..<4).map { n in cap.say("line \(n)", last: "no more", to: { logged.append($0) }) }
        #expect(results == [true, true, false, false])
        #expect(logged == ["line 0", "line 1", "no more"])
    }

    @Test func aSpentCapNeverBuildsItsText() {
        var cap = LogCap(1)
        var built = 0
        func text() -> String { built += 1; return "x" }
        cap.say(text(), last: "done", to: { _ in })
        cap.say(text(), last: "done", to: { _ in })
        #expect(built == 1)
    }

    @Test func aCapOfFiftyLogsFiftyLinesAndSaysSoOnce() {
        var cap = LogCap(50)
        let taken = (0..<60).map { _ in cap.take() }
        #expect(taken.compactMap { $0 }.count == 50)
        #expect(taken.filter { $0 == .last }.count == 1)
        #expect(taken[49] == .last)
    }
}
