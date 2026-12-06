import CoreGraphics
import Testing
import HushCore

@Suite struct HistorySwipeTests {
    // Fingers that start in the middle and move across by `dx` in `steps`, with natural scrolling unless told otherwise.
    private func swipe(_ dx: CGFloat, dy: CGFloat = 0, steps: Int = 10, inverted: Bool = true,
                       can: @escaping (HistorySwipe.Direction) -> Bool = { _ in true }) -> HistorySwipe {
        var swipe = HistorySwipe()
        swipe.begin(at: CGPoint(x: 0.4, y: 0.5))
        _ = swipe.scroll(deltaY: 0, inverted: inverted, can: can)
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            swipe.move(to: CGPoint(x: 0.4 + dx * t, y: 0.5 + dy * t))
            _ = swipe.scroll(deltaY: 0, inverted: inverted, can: can)
        }
        return swipe
    }

    @Test func fingersRightWithNaturalScrollingGoBackOnceTheyPassTheThreshold() {
        var past = swipe(0.081)
        #expect(past.direction == .back)
        #expect(past.progress.finished)
        #expect(past.end() == .back)
        var short = swipe(0.07)
        #expect(short.progress.amount > 0.8 && !short.progress.finished)
        #expect(short.end() == nil)
    }

    @Test func fingersLeftGoForwardAndTheOldScrollDirectionTurnsBothAround() {
        var forward = swipe(-0.09)
        #expect(forward.end() == .forward)
        var old = swipe(0.09, inverted: false)
        #expect(old.end() == .forward)
    }

    @Test func aWayThePageCantGoShowsNoArrowAndGoesNowhere() {
        var swipe = swipe(0.2, can: { $0 == .forward })
        #expect(!swipe.shows)
        #expect(swipe.end() == nil)
    }

    @Test func mostlyVerticalTravelIsAScroll() {
        var tall = swipe(0.1, dy: 0.3)
        #expect(tall.state == .cancelled)
        #expect(tall.end() == nil)
        // More vertical than sideways cancels once the vertical travel passes 0.01.
        #expect(swipe(0.03, dy: 0.025).state == .cancelled)
        #expect(swipe(0.1, dy: 0.005).state == .tracking)
    }

    @Test func theArrowGrowsWithTheTravelAndStopsAtOne() {
        #expect(abs(swipe(0.04).progress.amount - 0.5) < 0.001)
        #expect(swipe(0.3).progress.amount == 1)
        #expect(swipe(-0.3).progress.amount == 1)
    }

    @Test func thePageKeepsVerticalScrollsUntilTheSwipeTracks() {
        var swipe = HistorySwipe()
        swipe.begin(at: CGPoint(x: 0.4, y: 0.5))
        swipe.move(to: CGPoint(x: 0.405, y: 0.5))
        let flat = swipe.scroll(deltaY: 0, inverted: true, can: { _ in true })
        let tilted = swipe.scroll(deltaY: 2, inverted: true, can: { _ in true })
        #expect(flat && !tilted)
        swipe.move(to: CGPoint(x: 0.43, y: 0.5))
        #expect(swipe.state == .tracking)
        let tracked = swipe.scroll(deltaY: 2, inverted: true, can: { _ in true })
        #expect(tracked)
    }
}
