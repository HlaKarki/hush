import Dispatch
import Foundation

public enum TimeLimit {
    // Answers once on the queue, with what the work found, or with nil when the limit passes first.
    public static func run<T: Sendable>(within seconds: TimeInterval, on queue: DispatchQueue, work: @escaping @Sendable () -> T?,
                                        done: @escaping @Sendable (T?) -> Void) {
        let answer = Answer(done)
        queue.asyncAfter(deadline: .now() + seconds) { answer.give(nil) }
        // A dispatch queue stops at 64 blocked threads, so work that never returns gets a thread of its own.
        let thread = Thread {
            let found = work()
            queue.async { answer.give(found) }
        }
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    // Only the queue touches it.
    private final class Answer<T>: @unchecked Sendable {
        private var done: ((T?) -> Void)?

        init(_ done: @escaping (T?) -> Void) { self.done = done }

        func give(_ found: T?) {
            done?(found)
            done = nil
        }
    }
}
