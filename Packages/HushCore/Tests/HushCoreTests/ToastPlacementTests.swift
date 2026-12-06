import CoreGraphics
import Testing
import HushCore

@Suite struct ToastPlacementTests {
    private let card = CGSize(width: 900, height: 600)
    private let small = CGSize(width: 140, height: 32)

    @Test func aToastWithNothingAtTheTopStartsAtTheMargin() {
        #expect(ToastPlacement.top(toast: small, card: card, taken: []) == 12)
    }

    @Test func aPromptBesideTheToastLeavesItAtTheMargin() {
        let prompt = CGRect(x: 10, y: 10, width: 300, height: 120)
        #expect(ToastPlacement.top(toast: small, card: card, taken: [prompt]) == 12)
    }

    @Test func aPromptUnderTheToastPushesItBelowWithAGap() {
        let hang = CGRect(x: 290, y: 10, width: 320, height: 96)
        #expect(ToastPlacement.top(toast: small, card: card, taken: [hang]) == 114)
    }

    @Test func aWideToastGoesUnderEveryPromptItWouldCross() {
        let wide = CGSize(width: 868, height: 32)
        let prompt = CGRect(x: 10, y: 10, width: 300, height: 120)
        let find = CGRect(x: 590, y: 10, width: 300, height: 36)
        #expect(ToastPlacement.top(toast: wide, card: card, taken: [find, prompt]) == 138)
    }

    @Test func aPromptCloserThanTheGapCounts() {
        let near = CGRect(x: 525, y: 10, width: 300, height: 40)
        #expect(ToastPlacement.top(toast: small, card: card, taken: [near]) == 58)
        let clear = CGRect(x: 529, y: 10, width: 300, height: 40)
        #expect(ToastPlacement.top(toast: small, card: card, taken: [clear]) == 12)
    }

    @Test func aPromptLowerDownThePageLeavesTheToastAtTheTop() {
        let beside = CGRect(x: 300, y: 240, width: 300, height: 120)
        #expect(ToastPlacement.top(toast: small, card: card, taken: [beside]) == 12)
    }

    @Test func aToastPushedDownStopsUnderTheNextPromptToo() {
        let first = CGRect(x: 300, y: 10, width: 300, height: 60)
        let second = CGRect(x: 300, y: 90, width: 300, height: 60)
        #expect(ToastPlacement.top(toast: small, card: card, taken: [second, first]) == 158)
    }

    @Test func aCardWithNoRoomUnderThePromptsKeepsTheToastAtTheMargin() {
        let short = CGSize(width: 900, height: 150)
        let hang = CGRect(x: 290, y: 10, width: 320, height: 120)
        #expect(ToastPlacement.top(toast: small, card: short, taken: [hang]) == 12)
    }
}
