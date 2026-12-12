import CoreGraphics
import Testing
import HushCore

@Suite struct WindowPlacementTests {
    let main = CGRect(x: 0, y: 0, width: 1728, height: 1080)
    let right = CGRect(x: 1728, y: 0, width: 2560, height: 1415)
    let minimum = CGSize(width: 640, height: 420)

    @Test func aFrameOnItsScreenStaysPut() {
        let saved = CGRect(x: 100, y: 100, width: 1000, height: 700)
        #expect(WindowPlacement.frame(saved: saved, screens: [main], minimum: minimum) == saved)
    }

    @Test func aFramePartlyOffItsScreenMovesOntoIt() {
        let saved = CGRect(x: 1500, y: -50, width: 1000, height: 700)
        #expect(WindowPlacement.frame(saved: saved, screens: [main], minimum: minimum)
            == CGRect(x: 728, y: 0, width: 1000, height: 700))
    }

    @Test func theScreenTheFrameOverlapsMostHoldsIt() {
        let saved = CGRect(x: 1600, y: 100, width: 1200, height: 800)
        #expect(WindowPlacement.frame(saved: saved, screens: [main, right], minimum: minimum)
            == CGRect(x: 1728, y: 100, width: 1200, height: 800))
    }

    @Test func aFrameOnNoScreenKeepsItsSizeInTheMiddleOfTheMainScreen() {
        let saved = CGRect(x: -20000, y: 0, width: 1000, height: 700)
        #expect(WindowPlacement.frame(saved: saved, screens: [main, right], minimum: minimum)
            == CGRect(x: 364, y: 190, width: 1000, height: 700))
    }

    @Test func theSizeStaysBetweenTheMinimumAndTheScreen() {
        #expect(WindowPlacement.frame(saved: CGRect(x: 0, y: 0, width: 3000, height: 2000), screens: [main], minimum: minimum) == main)
        #expect(WindowPlacement.frame(saved: CGRect(x: 10, y: 10, width: 300, height: 200), screens: [main], minimum: minimum)
            == CGRect(x: 10, y: 10, width: 640, height: 420))
    }

    @Test func noScreensGiveNoFrame() {
        #expect(WindowPlacement.frame(saved: main, screens: [], minimum: minimum) == nil)
    }

    @Test func aNewWindowOpensAtTheSavedFrameWhenNoneIsThere() {
        let saved = CGRect(x: 100, y: 100, width: 900, height: 600)
        #expect(WindowPlacement.opening(saved: saved, taken: [], screens: [main], minimum: minimum) == saved)
        let elsewhere = CGRect(x: 400, y: 400, width: 900, height: 600)
        #expect(WindowPlacement.opening(saved: saved, taken: [elsewhere], screens: [main], minimum: minimum) == saved)
    }

    @Test func aNewWindowStepsDownAndRightPastEachOpenWindowAtThePlace() {
        let saved = CGRect(x: 100, y: 300, width: 900, height: 600)
        let first = CGRect(x: 124, y: 276, width: 900, height: 600)
        #expect(WindowPlacement.opening(saved: saved, taken: [saved], screens: [main], minimum: minimum) == first)
        let second = CGRect(x: 148, y: 252, width: 900, height: 600)
        #expect(WindowPlacement.opening(saved: saved, taken: [saved, first], screens: [main], minimum: minimum) == second)
    }

    @Test func aSteppedFrameStillLandsOnTheScreen() {
        let saved = CGRect(x: 800, y: 0, width: 900, height: 600)
        let opened = WindowPlacement.opening(saved: saved, taken: [saved], screens: [main], minimum: minimum)
        #expect(opened.map { main.contains($0) } == true)
    }

    @Test func noScreenMeansNoFrame() {
        #expect(WindowPlacement.opening(saved: CGRect(x: 0, y: 0, width: 900, height: 600), taken: [], screens: [], minimum: minimum) == nil)
    }
}
