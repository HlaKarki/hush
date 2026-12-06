import Testing
import HushCore

@Suite struct DockMotionTests {
    private func near(_ a: Double, _ b: Double, _ slack: Double = 0.0005) -> Bool { abs(a - b) <= slack }

    @Test func aLinearCurveGivesBackItsInput() {
        let line = DockMotion.Curve(0, 0, 1, 1)
        for x in [0, 0.1, 0.37, 0.5, 0.9, 1] { #expect(near(line.value(x), x)) }
    }

    @Test func theDockCurveMatchesValuesWorkedOutByBisection() {
        let curve = DockMotion.curve
        #expect(near(curve.value(0.1), 0.1872))
        #expect(near(curve.value(0.25), 0.4534))
        #expect(near(curve.value(0.5), 0.7713))
        #expect(near(curve.value(0.75), 0.9361))
        #expect(curve.value(0) == 0)
        #expect(curve.value(1) == 1)
    }

    @Test func aCurveClampsItsInputAndNeverGoesBack() {
        let curve = DockMotion.curve
        #expect(curve.value(-2) == 0)
        #expect(curve.value(3) == 1)
        var last = 0.0
        for step in 0...200 {
            let value = curve.value(Double(step) / 200)
            #expect(value >= last)
            last = value
        }
    }

    @Test func aFullRunTakesTheFullTimeAndEndsOnItsTarget() {
        let run = DockMotion.Run(from: 0, to: 1, start: 0, full: 0.2)
        #expect(run.duration == 0.2)
        #expect(run.shown(at: 0) == 0)
        #expect(near(run.shown(at: 0.05), 0.4534))
        #expect(run.shown(at: 0.2) == 1)
        #expect(run.shown(at: 1) == 1)
        #expect(!run.ended(at: 0.19))
        #expect(run.ended(at: 0.2))
    }

    @Test func aHideRunsDownFromOne() {
        let run = DockMotion.Run(from: 1, to: 0, start: 4, full: 0.15)
        #expect(run.shown(at: 4) == 1)
        #expect(near(run.shown(at: 4.075), 1 - 0.7713))
        #expect(run.shown(at: 4.15) == 0)
    }

    @Test func aTurnaroundStartsWhereItShowsAndTakesItsShareOfTheTime() {
        let back = DockMotion.Run(from: 0.3, to: 1, start: 2, full: 0.2)
        #expect(near(back.duration, 0.14))
        #expect(back.shown(at: 2) == 0.3)
        #expect(near(back.shown(at: 2.07), 0.3 + 0.7 * 0.7713))
        #expect(back.shown(at: 2.14) == 1)
    }

    @Test func aRunWithNowhereToGoEndsAtOnce() {
        let run = DockMotion.Run(from: 1, to: 1, start: 7, full: 0.2)
        #expect(run.duration == 0)
        #expect(run.ended(at: 7))
        #expect(run.shown(at: 7) == 1)
    }

    @Test func theSidebarLeavesByItsWholeWidthWhileTheCardKeepsItsGap() {
        let shown = DockMotion.sidebar(shown: 1, width: 240)
        #expect(shown.leading == 0)
        #expect(shown.gap == 0)
        #expect(shown.lights == 0)
        let hidden = DockMotion.sidebar(shown: 0, width: 240)
        #expect(hidden.leading == -240)
        #expect(hidden.gap == 8)
        #expect(hidden.lights == 1)
        let mid = DockMotion.sidebar(shown: 0.25, width: 240)
        #expect(mid.leading == -180)
        #expect(mid.gap == 6)
        #expect(mid.lights == 0.75)
        // The card's left edge is the sidebar's right edge plus the gap, so it runs from 8 to the sidebar's width.
        #expect(mid.leading + 240 + mid.gap == 66)
    }

    @Test func thePanelTakesItsWidthAndOneMoreGapFromTheCard() {
        #expect(DockMotion.panel(shown: 0, width: 360) == 8)
        #expect(DockMotion.panel(shown: 1, width: 360) == 376)
        #expect(DockMotion.panel(shown: 0.5, width: 360) == 192)
    }
}
