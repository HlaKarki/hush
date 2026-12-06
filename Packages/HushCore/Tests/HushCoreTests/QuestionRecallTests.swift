import Testing
import HushCore

@Suite struct QuestionRecallTests {
    typealias Recall = QuestionRecall.Recall

    @Test func upWithNoRecallTakesTheNewestQuestionAndKeepsWhatWasTyped() {
        let asked = ["first", "second", "third"]
        let step = QuestionRecall.step(asked, typed: "my draft", recall: nil, up: true)
        #expect(step?.text == "third")
        #expect(step?.recall == Recall(at: 2, kept: "my draft"))
        let empty = QuestionRecall.step(asked, typed: "", recall: nil, up: true)
        #expect(empty?.text == "third")
        #expect(empty?.recall == Recall(at: 2, kept: ""))
    }

    @Test func upDuringARecallWalksOlderAndStopsAtTheOldest() {
        let asked = ["first", "second", "third"]
        let one = QuestionRecall.step(asked, typed: "third", recall: Recall(at: 2, kept: "draft"), up: true)
        #expect(one?.text == "second")
        #expect(one?.recall == Recall(at: 1, kept: "draft"))
        let two = QuestionRecall.step(asked, typed: "second", recall: one?.recall, up: true)
        #expect(two?.text == "first")
        let end = QuestionRecall.step(asked, typed: "first", recall: two?.recall, up: true)
        #expect(end?.text == "first")
        #expect(end?.recall == Recall(at: 0, kept: "draft"))
    }

    @Test func downDuringARecallWalksNewerAndPastTheNewestGivesBackWhatWasKept() {
        let asked = ["first", "second", "third"]
        let up = QuestionRecall.step(asked, typed: "first", recall: Recall(at: 0, kept: "draft"), up: false)
        #expect(up?.text == "second")
        #expect(up?.recall == Recall(at: 1, kept: "draft"))
        let last = QuestionRecall.step(asked, typed: "second", recall: up?.recall, up: false)
        #expect(last?.text == "third")
        let back = QuestionRecall.step(asked, typed: "third", recall: last?.recall, up: false)
        #expect(back?.text == "draft")
        #expect(back?.recall == nil)
    }

    @Test func downWithNoRecallLeavesTheKeyToTheField() {
        #expect(QuestionRecall.step(["a", "b"], typed: "", recall: nil, up: false) == nil)
        #expect(QuestionRecall.step(["a", "b"], typed: "draft", recall: nil, up: false) == nil)
    }

    @Test func textThatNoLongerMatchesTheRecalledQuestionStartsAFreshRecall() {
        let asked = ["first", "second", "third"]
        let edited = QuestionRecall.step(asked, typed: "third plus", recall: Recall(at: 2, kept: "old"), up: true)
        #expect(edited?.text == "third")
        #expect(edited?.recall == Recall(at: 2, kept: "third plus"))
        #expect(QuestionRecall.step(asked, typed: "third plus", recall: Recall(at: 2, kept: "old"), up: false) == nil)
    }

    @Test func aRepeatedQuestionIsOneEntryAndAQuestionAskedAgainLaterIsNotAFold() {
        let asked = ["first", "again", "again", "last"]
        let step = QuestionRecall.step(asked, typed: "", recall: nil, up: true)
        #expect(step?.recall?.at == 2)
        let back = QuestionRecall.step(asked, typed: "last", recall: step?.recall, up: true)
        #expect(back?.text == "again")
        let past = QuestionRecall.step(asked, typed: "again", recall: back?.recall, up: true)
        #expect(past?.text == "first")
    }

    @Test func aQuestionAskedTwiceWithAnotherBetweenWalksPastBothWithoutLooping() {
        let asked = ["same", "other", "same"]
        var recall: Recall?
        var typed = "draft"
        var seen: [String] = []
        for _ in 0..<5 {
            guard let step = QuestionRecall.step(asked, typed: typed, recall: recall, up: true) else { break }
            seen.append(step.text)
            typed = step.text
            recall = step.recall
        }
        #expect(seen == ["same", "other", "same", "same", "same"])
        #expect(recall == Recall(at: 0, kept: "draft"))
        let down = QuestionRecall.step(asked, typed: "same", recall: Recall(at: 0, kept: "draft"), up: false)
        #expect(down?.text == "other")
    }

    @Test func noQuestionsLeavesBothKeysToTheField() {
        #expect(QuestionRecall.step([], typed: "", recall: nil, up: true) == nil)
        #expect(QuestionRecall.step([], typed: "draft", recall: nil, up: true) == nil)
        #expect(QuestionRecall.step([], typed: "", recall: nil, up: false) == nil)
    }
}
