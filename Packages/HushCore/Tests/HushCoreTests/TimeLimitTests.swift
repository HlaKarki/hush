import Dispatch
import Testing
import HushCore

@Suite struct TimeLimitTests {
    private let queue = DispatchQueue(label: "dev.hla.hush.test.limit")
    private let gate = DispatchSemaphore(value: 0)
    private let answers = Answers()

    // Only the queue touches it.
    private final class Answers: @unchecked Sendable {
        var all: [String?] = []
    }

    private final class Ended: Sendable {
        let then: @Sendable () -> Void
        init(_ then: @escaping @Sendable () -> Void) { self.then = then }
        deinit { then() }
    }

    // Work that never returns would hang a failing test, so it gives up long after any answer is due.
    private var stuck: @Sendable () -> String? {
        { [gate] in _ = gate.wait(timeout: .now() + 20); return "late" }
    }

    @Test func workThatNeverReturnsHoldsUpNoOtherWork() async {
        let count = 100
        for _ in 0..<count { TimeLimit.run(within: 3600, on: queue, work: stuck) { [answers] in answers.all.append($0) } }
        await withCheckedContinuation { done in
            TimeLimit.run(within: 3600, on: queue) { "read" } done: { [answers] in answers.all.append($0); done.resume() }
        }
        #expect(queue.sync { answers.all } == ["read"])
        for _ in 0..<count { gate.signal() }
    }

    @Test func workPastTheLimitAnswersNilAndItsLateResultIsDropped() async {
        await withCheckedContinuation { done in
            let ended = Ended { done.resume() }
            TimeLimit.run(within: 0.01, on: queue) { [stuck] in withExtendedLifetime(ended) { stuck() } } done: { [answers, gate] in
                answers.all.append($0)
                gate.signal()
            }
        }
        #expect(queue.sync { answers.all } == [nil])
    }

    @Test func workInTimeAnswersOnceThoughTheLimitPassesLater() async {
        await withCheckedContinuation { done in
            TimeLimit.run(within: 0.05, on: queue) { "read" } done: { [answers] in answers.all.append($0) }
            queue.asyncAfter(deadline: .now() + 0.06) { done.resume() }
        }
        #expect(queue.sync { answers.all.count } == 1)
    }
}
