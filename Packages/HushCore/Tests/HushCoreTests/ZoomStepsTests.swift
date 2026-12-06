import Testing
import HushCore

@Suite struct ZoomStepsTests {
    @Test func zoomMovesThroughChromesStepsAndStopsAtBothEnds() {
        #expect(ZoomSteps.next(after: 1) == 1.1)
        #expect(ZoomSteps.previous(before: 1) == 0.9)
        #expect(ZoomSteps.next(after: 0.25) == 1.0 / 3)
        #expect(ZoomSteps.next(after: 5) == nil)
        #expect(ZoomSteps.previous(before: 0.25) == nil)
    }

    // A zoom kept as a Float reads 90% as 0.8999999761581421, and a site's zoom can sit between steps.
    @Test func noisyAndOffStepFactorsMoveToTheNearestStepInThatDirection() {
        #expect(ZoomSteps.next(after: 0.8999999761581421) == 1)
        #expect(ZoomSteps.previous(before: 0.8999999761581421) == 0.8)
        #expect(ZoomSteps.next(after: 1.17) == 1.25)
        #expect(ZoomSteps.previous(before: 1.17) == 1.1)
    }

    @Test func percentRoundsAndIsNilAtActualSize() {
        #expect(ZoomSteps.percent(1.100000023841858) == 110)
        #expect(ZoomSteps.percent(1.0 / 3) == 33)
        #expect(ZoomSteps.percent(0.9999999) == nil)
    }
}
