import Testing
@testable import HushCore

@Suite struct LateInputsTests {
    @Test func anInputOnTimeIsNotLate() {
        var inputs = LateInputs()
        #expect(inputs.late(made: 10, handled: 10.049) == nil)
    }

    @Test func theFirstInputOfABacklogAnswersHowLongItWaited() {
        var inputs = LateInputs()
        let ms = inputs.late(made: 10, handled: 10.5)
        #expect(ms == 500)
    }

    @Test func inputsMadeBeforeTheBacklogDrainedAnswerNothing() {
        var inputs = LateInputs()
        _ = inputs.late(made: 10, handled: 10.5)
        let second = inputs.late(made: 10.1, handled: 10.501)
        let third = inputs.late(made: 10.4, handled: 10.502)
        #expect(second == nil)
        #expect(third == nil)
    }

    @Test func anInputMadeAfterTheBacklogDrainedStartsANewOne() {
        var inputs = LateInputs()
        _ = inputs.late(made: 10, handled: 10.5)
        _ = inputs.late(made: 10.1, handled: 10.501)
        let next = inputs.late(made: 10.6, handled: 10.72)
        #expect(next.map { ($0 * 10).rounded() / 10 } == 120)
    }

    @Test func aLateInputLongAfterTheLastOneIsANewBacklogWithNoInputOnTimeBetween() {
        var inputs = LateInputs()
        _ = inputs.late(made: 10, handled: 10.5)
        let later = inputs.late(made: 700, handled: 700.2)
        #expect(later.map { $0.rounded() } == 200)
    }

    @Test func anInputOlderThanTheStaleLimitOrFromTheFutureAnswersNothingAndStartsNoBacklog() {
        var inputs = LateInputs()
        let stale = inputs.late(made: 10, handled: 41)
        let future = inputs.late(made: 50, handled: 49)
        let real = inputs.late(made: 40, handled: 41.5)
        #expect(stale == nil)
        #expect(future == nil)
        #expect(real == 1500)
    }
}
