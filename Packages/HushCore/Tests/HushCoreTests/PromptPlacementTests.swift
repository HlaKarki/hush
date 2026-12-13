import CoreGraphics
import Testing
import HushCore

@Suite struct PromptPlacementTests {
    private let card = CGSize(width: 1000, height: 700)
    private let prompt = CGSize(width: 300, height: 90)

    @Test func anAskWithNoClickTakesTheTopLeft() {
        #expect(PromptPlacement.origin(card: card, prompt: prompt, click: nil) == CGPoint(x: 10, y: 10))
    }

    @Test func aClickPutsThePromptBelowItAndCenteredOnIt() {
        #expect(PromptPlacement.origin(card: card, prompt: prompt, click: CGPoint(x: 600, y: 200)) == CGPoint(x: 450, y: 212))
    }

    @Test func aClickNearASideKeepsThePromptInsideTheCard() {
        #expect(PromptPlacement.origin(card: card, prompt: prompt, click: CGPoint(x: 980, y: 200)) == CGPoint(x: 690, y: 212))
        #expect(PromptPlacement.origin(card: card, prompt: prompt, click: CGPoint(x: 20, y: 200)) == CGPoint(x: 10, y: 212))
    }

    @Test func aClickNearTheBottomPutsThePromptAboveIt() {
        #expect(PromptPlacement.origin(card: card, prompt: prompt, click: CGPoint(x: 600, y: 588)) == CGPoint(x: 450, y: 600))
        #expect(PromptPlacement.origin(card: card, prompt: prompt, click: CGPoint(x: 600, y: 589)) == CGPoint(x: 450, y: 487))
    }

    @Test func thePromptNeverCoversTheClick() {
        for y in stride(from: CGFloat(0), through: 700, by: 7) {
            let click = CGPoint(x: 500, y: y)
            let origin = PromptPlacement.origin(card: card, prompt: prompt, click: click)
            #expect(!CGRect(origin: origin, size: prompt).contains(click))
        }
    }

    @Test func aCardTooShortToClearTheClickKeepsTheTopLeft() {
        let short = CGSize(width: 1000, height: 150)
        #expect(PromptPlacement.origin(card: short, prompt: prompt, click: CGPoint(x: 600, y: 80)) == CGPoint(x: 10, y: 10))
    }

    @Test func anAskFromAButtonSitsUnderItWithItsRightEdgeOnTheButtons() {
        let button = CGRect(x: 700, y: 120, width: 140, height: 40)
        #expect(PromptPlacement.origin(card: card, prompt: prompt, under: button) == CGPoint(x: 540, y: 166))
    }

    @Test func anAskFromAButtonNearASideOrTheBottomStaysInsideTheCard() {
        #expect(PromptPlacement.origin(card: card, prompt: prompt, under: CGRect(x: 20, y: 120, width: 60, height: 40)) == CGPoint(x: 10, y: 166))
        #expect(PromptPlacement.origin(card: card, prompt: prompt, under: CGRect(x: 960, y: 120, width: 60, height: 40)) == CGPoint(x: 690, y: 166))
        #expect(PromptPlacement.origin(card: card, prompt: prompt, under: CGRect(x: 700, y: 600, width: 140, height: 40)) == CGPoint(x: 540, y: 504))
    }

    @Test func anAskFromAButtonInACardTooShortKeepsTheTopLeft() {
        let short = CGSize(width: 1000, height: 150)
        #expect(PromptPlacement.origin(card: short, prompt: prompt, under: CGRect(x: 700, y: 50, width: 140, height: 40)) == CGPoint(x: 10, y: 10))
    }
}
