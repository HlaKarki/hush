import Foundation

// A WebKit callback and a timer, or two callbacks, race to answer one thing, so whichever comes second does nothing.
@MainActor
final class AnswerOnce<T> {
    private var run: ((T) -> Void)?

    init(_ run: @escaping (T) -> Void) { self.run = run }

    func answer(_ value: T) {
        let run = run
        self.run = nil
        run?(value)
    }

    func drop() { run = nil }
}

extension AnswerOnce {
    convenience init<U>(resuming done: CheckedContinuation<U, Error>) where T == Result<U, Error> {
        self.init { done.resume(with: $0) }
    }
}

@MainActor
enum Race {
    // Gives the first answer `start` hands over, or `fallback` when `seconds` pass first. The timer goes with an answer.
    static func first<T>(within seconds: TimeInterval, else fallback: @escaping () -> T,
                         _ start: (@escaping (T) -> Void) -> Void, then finish: @escaping (T) -> Void) {
        let once = AnswerOnce(finish)
        let timer = DispatchWorkItem { once.answer(fallback()) }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timer)
        start { value in
            timer.cancel()
            once.answer(value)
        }
    }

    static func first<T>(within seconds: TimeInterval, else fallback: @escaping () -> T, _ start: (@escaping (T) -> Void) -> Void) async -> T {
        await withCheckedContinuation { done in
            first(within: seconds, else: fallback, start) { done.resume(returning: $0) }
        }
    }
}
