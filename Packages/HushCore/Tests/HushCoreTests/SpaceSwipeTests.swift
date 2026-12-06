import Testing
import HushCore

@Suite struct SpaceSwipeTests {
    // Feeds one gesture 16 ms a move from t = 10: the first move begins it, the rest change it, and it lifts after `rest` seconds.
    private func gesture(_ swipe: inout SpaceSwipe, _ moves: [(dx: Double, dy: Double)], rest: Double = 0.016,
                         end: SpaceSwipe.Phase = .ended) -> [SpaceSwipe.Event] {
        var events: [SpaceSwipe.Event] = []
        var time = 10.0
        for (index, move) in moves.enumerated() {
            events.append(swipe.feed(index == 0 ? .began : .changed, dx: move.dx, dy: move.dy, at: time))
            time += 0.016
        }
        events.append(swipe.feed(end, dx: 0, dy: 0, at: time - 0.016 + rest))
        return events
    }

    private func travels(_ events: [SpaceSwipe.Event]) -> [Double] {
        events.compactMap { if case .track(let travel, _) = $0 { travel } else { nil } }
    }

    private func steps(_ events: [SpaceSwipe.Event]) -> [Int] {
        events.compactMap { if case .track(_, let step) = $0 { step } else { nil } }
    }

    private func lift(_ events: [SpaceSwipe.Event]) -> (travel: Double, velocity: Double)? {
        guard case .lift(let travel, let velocity) = events.last else { return nil }
        return (travel, velocity)
    }

    @Test func theTravelFollowsTheFingersFromWhereTheyStarted() {
        var swipe = SpaceSwipe()
        let events = gesture(&swipe, Array(repeating: (-4, 0), count: 5))
        #expect(events[0] == .pass)
        #expect(travels(events) == [-8, -12, -16, -20])
        #expect(lift(events)?.travel == -20)
    }

    @Test func fingersRightTravelTheOtherWay() {
        var swipe = SpaceSwipe()
        #expect(travels(gesture(&swipe, Array(repeating: (10, 1), count: 3))) == [10, 20, 30])
    }

    @Test func aVerticalScrollWithSidewaysDriftNeverTracks() {
        var swipe = SpaceSwipe()
        let events = gesture(&swipe, Array(repeating: (-4, 10), count: 30))
        #expect(events.allSatisfy { $0 == .pass })
    }

    @Test func theReduceMotionStepComesOnceWhenTheTravelReaches50() {
        var swipe = SpaceSwipe()
        let events = gesture(&swipe, Array(repeating: (-10, 0), count: 30))
        #expect(steps(events) == [1])
        if case .track(let travel, let step) = events[4] {
            #expect(travel == -50)
            #expect(step == 1)
        } else {
            Issue.record("the fifth move should track")
        }
        #expect(steps(gesture(&swipe, Array(repeating: (10, 0), count: 10))) == [-1])
        #expect(steps(gesture(&swipe, Array(repeating: (-10, 0), count: 4))).isEmpty)
    }

    @Test func theVelocityIsTheTravelPerSecondOverTheLastTenthOfASecond() throws {
        var swipe = SpaceSwipe()
        let moving = try #require(lift(gesture(&swipe, Array(repeating: (-8, 0), count: 20))))
        #expect(abs(moving.velocity - -500) < 1)
        let rested = try #require(lift(gesture(&swipe, Array(repeating: (-8, 0), count: 20), rest: 0.2)))
        #expect(rested.velocity == 0)
        #expect(rested.travel == -160)
    }

    @Test func aCancelledGestureCancelsAndAnUntrackedEndPasses() {
        var swipe = SpaceSwipe()
        #expect(gesture(&swipe, Array(repeating: (-10, 0), count: 5), end: .cancelled).last == .cancel)
        #expect(gesture(&swipe, Array(repeating: (-4, 10), count: 5)).last == .pass)
        #expect(gesture(&swipe, Array(repeating: (-4, 10), count: 5), end: .cancelled).last == .pass)
    }

    @Test func eachNewGestureStartsFromZero() {
        var swipe = SpaceSwipe()
        _ = gesture(&swipe, Array(repeating: (-4, 10), count: 5))
        #expect(travels(gesture(&swipe, Array(repeating: (-10, 0), count: 2))) == [-10, -20])
        #expect(travels(gesture(&swipe, Array(repeating: (10, 0), count: 2))) == [10, 20])
    }

    @Test func momentumAndMouseWheelEventsPassThrough() {
        var swipe = SpaceSwipe()
        #expect(swipe.feed(.other, dx: -200, dy: 0, at: 1) == .pass)
    }

    @Test func theListStaysUnderTheFingersWhenASpaceWaitsThatWay() {
        #expect(SpaceSwipe.shown(travel: -130, width: 240, canGo: true) == -130)
        #expect(SpaceSwipe.shown(travel: 300, width: 240, canGo: true) == 300)
    }

    @Test func pastTheLastSpaceTheListStretchesLessTheFurtherTheFingersGo() {
        let short = SpaceSwipe.shown(travel: 40, width: 240, canGo: false)
        let long = SpaceSwipe.shown(travel: 400, width: 240, canGo: false)
        let huge = SpaceSwipe.shown(travel: 40_000, width: 240, canGo: false)
        #expect(abs(short - 40 * 240 / (40 * 0.55 + 240) * 0.55) < 0.001)
        #expect(short > 0 && short < 40)
        #expect(long > short && long < 400)
        #expect(huge < 240)
        #expect(SpaceSwipe.shown(travel: -40, width: 240, canGo: false) == -short)
        #expect(SpaceSwipe.shown(travel: 0, width: 240, canGo: false) == 0)
    }

    @Test func aLiftPastHalfTheWidthCommits() {
        #expect(SpaceSwipe.commits(travel: -130, velocity: 0, width: 240, canGo: true))
        #expect(SpaceSwipe.commits(travel: 121, velocity: 0, width: 240, canGo: true))
    }

    @Test func aSlowShortLiftGoesBack() {
        #expect(!SpaceSwipe.commits(travel: -60, velocity: -100, width: 240, canGo: true))
        #expect(!SpaceSwipe.commits(travel: -119, velocity: 0, width: 240, canGo: true))
    }

    @Test func aFastShortFlickCommits() {
        #expect(SpaceSwipe.commits(travel: -40, velocity: -800, width: 240, canGo: true))
        #expect(SpaceSwipe.commits(travel: 30, velocity: 600, width: 240, canGo: true))
    }

    @Test func aFlickBackGoesBackFromPastHalf() {
        #expect(!SpaceSwipe.commits(travel: -150, velocity: 600, width: 240, canGo: true))
    }

    @Test func withNoSpaceThatWayNothingCommits() {
        #expect(!SpaceSwipe.commits(travel: -200, velocity: -2000, width: 240, canGo: false))
        #expect(!SpaceSwipe.commits(travel: 0, velocity: -2000, width: 240, canGo: true))
    }

    @Test func theSpringStartsAtTheFingersSpeedInDistancesPerSecond() {
        let toward = SpaceSwipe.springVelocity(-1000, from: -100, to: -240, response: 0.3)
        #expect(abs(toward - 1000.0 / 140) < 0.001)
        let away = SpaceSwipe.springVelocity(500, from: -100, to: -240, response: 0.3)
        #expect(abs(away - -500.0 / 140) < 0.001)
    }

    @Test func theSpringNeverStartsFastEnoughToOvershoot() {
        #expect(SpaceSwipe.springVelocity(-10_000, from: -100, to: -240, response: 0.3) == 2 * .pi / 0.3)
        #expect(SpaceSwipe.springVelocity(-1000, from: -239.8, to: -240, response: 0.3) == 0)
    }

    // Feeds wheel notches at the given times, all with the same deltas.
    private func spin(_ swipe: inout SpaceSwipe, dx: Double, dy: Double = 0,
                      at times: [Double]) -> (steps: [Int], claimed: [Bool]) {
        var steps: [Int] = []
        var claimed: [Bool] = []
        for time in times {
            let fed = swipe.wheel(dx: dx, dy: dy, at: time)
            claimed.append(fed.claimed)
            if let step = fed.step { steps.append(step) }
        }
        return (steps, claimed)
    }

    @Test func aSidewaysWheelSpinStepsOnceTowardTheContentItReveals() {
        var swipe = SpaceSwipe()
        let run = spin(&swipe, dx: -1, at: [100, 100.03, 100.06, 100.09, 100.12, 100.15, 100.18, 100.21])
        #expect(run.steps == [1])
        #expect(run.claimed.allSatisfy { $0 })
    }

    @Test func aSpinTheOtherWayStepsBack() {
        var swipe = SpaceSwipe()
        #expect(spin(&swipe, dx: 3, at: [5, 5.02, 5.04]).steps == [-1])
    }

    @Test func aPauseLongerThanTheQuietGapStartsANewSpin() {
        var swipe = SpaceSwipe()
        #expect(spin(&swipe, dx: -1, at: [10, 10.1, 10.2, 10.6, 10.7]).steps == [1, 1])
        #expect(spin(&swipe, dx: 1, at: [11.1, 11.2]).steps == [-1])
    }

    @Test func aSpinThatNeverPausesStaysOneStep() {
        var swipe = SpaceSwipe()
        #expect(spin(&swipe, dx: -1, at: (0..<20).map { 50 + Double($0) * 0.3 }).steps == [1])
    }

    @Test func aMostlyVerticalWheelPassesThroughAndKeepsTheSpinsApart() {
        var swipe = SpaceSwipe()
        let vertical = spin(&swipe, dx: 0.5, dy: 3, at: [20, 20.03, 20.06])
        #expect(vertical.steps.isEmpty)
        #expect(!vertical.claimed.contains(true))
        #expect(!swipe.wheel(dx: 0, dy: -2, at: 20.1).claimed)
        #expect(spin(&swipe, dx: -1, at: [20.2]).steps == [1])
    }
}
