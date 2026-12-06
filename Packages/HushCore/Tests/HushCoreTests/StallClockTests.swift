import HushCore
import Testing

@Suite struct StallClockTests {
    typealias Point = StallClock.Point

    private func clock(_ points: [(Point, Double)]) -> StallClock {
        var clock = StallClock()
        for (point, at) in points { _ = clock.pass(point, at: at) }
        return clock
    }

    @Test func anAwakeStretchStartsAtTheFirstPointAfterASleepAndAtEveryWake() {
        var clock = StallClock()
        #expect(clock.wakes(at: .timers))
        #expect(!clock.wakes(at: .sleeps))
        _ = clock.pass(.timers, at: 1)
        #expect(!clock.wakes(at: .sources))
        #expect(clock.wakes(at: .woke))
        _ = clock.pass(.sleeps, at: 1.01)
        #expect(clock.wakes(at: .entry))
    }

    @Test func aStallIsSampledEvery30MsAndPastThe20thSampleOnEachWholeSecondSoOneLandsAtTheHang() {
        #expect(StallClock.sampleDue(after: 0) == 0.03)
        #expect(abs(StallClock.sampleDue(after: 19) - 0.6) < 1e-9)
        #expect(StallClock.sampleDue(after: 20) == 1)
        #expect(StallClock.sampleDue(after: 22) == TraceLimits.hang)
    }

    @Test func aGapUnderTheLimitIsNoStall() {
        var clock = clock([(.timers, 1.0)])
        let stall = clock.pass(.sources, at: 1.029)
        #expect(stall == nil)
    }

    @Test func aGapOfTheLimitIsAStallThatBeganAtTheEarlierCheckpoint() throws {
        var clock = clock([(.timers, 1.0)])
        let found = clock.pass(.sources, at: 1.03)
        let stall = try #require(found)
        #expect(stall.began == 1.0)
        #expect(abs(stall.ms - 30) < 1e-9)
        #expect(stall.phase == .work)
    }

    @Test func drawingThenSleepsIsDrawing() throws {
        var clock = clock([(.drawing, 2.0)])
        let stall = clock.pass(.sleeps, at: 2.1)
        #expect(stall?.phase == .drawing)
        #expect(abs((stall?.ms ?? 0) - 100) < 1e-9)
    }

    @Test func exitThenEntryIsHandlingAnEvent() {
        var clock = clock([(.exit, 3.0)])
        let stall = clock.pass(.entry, at: 3.05)
        #expect(stall?.phase == .events)
    }

    @Test func exitThenASleepNoObserverSawIsHandlingAnEvent() {
        var clock = clock([(.exit, 3.0)])
        let stall = clock.pass(.sleeps, at: 3.2)
        #expect(stall?.phase == .events)
    }

    @Test(arguments: [
        (Point.sources, Point.entry), (.timers, .sources), (.drawing, .timers), (.exit, .timers),
        (.timers, .sleeps), (.entry, .exit), (.sources, .drawing), (.woke, .timers),
    ])
    func everyOtherGapIsWork(began: Point, ended: Point) {
        var clock = clock([(began, 4.0)])
        let stall = clock.pass(ended, at: 4.2)
        #expect(stall?.phase == .work)
    }

    @Test func theNextGapRunsFromThePointThatEndedAStall() {
        var clock = clock([(.timers, 1.0), (.sources, 1.2)])
        let stall = clock.pass(.drawing, at: 1.21)
        #expect(stall == nil)
        #expect(clock.last == 1.21)
    }

    @Test func sleepsEndsAGapAndTimeAsleepIsNoGap() {
        var clock = clock([(.timers, 1.0)])
        let before = clock.pass(.sleeps, at: 1.05)
        #expect(before?.began == 1.0)
        #expect(clock.last == 0)
        let woke = clock.pass(.woke, at: 10.0)
        #expect(woke == nil)
        #expect(clock.last == 10.0)
        let after = clock.pass(.timers, at: 10.01)
        #expect(after == nil)
    }

    @Test func wokeNeverAnswersAStall() {
        var clock = clock([(.timers, 1.0)])
        let stall = clock.pass(.woke, at: 5.0)
        #expect(stall == nil)
        #expect(clock.last == 5.0)
    }

    @Test func aPointWhileAsleepOnlyStartsTheClock() {
        var fresh = StallClock()
        #expect(fresh.last == 0)
        let first = fresh.pass(.timers, at: 5.0)
        #expect(first == nil)
        #expect(fresh.last == 5.0)
        var slept = clock([(.timers, 1.0), (.sleeps, 1.01)])
        let next = slept.pass(.sources, at: 9.0)
        #expect(next == nil)
        #expect(slept.last == 9.0)
    }

    @Test func sleepsWhileAsleepStaysAsleep() {
        var clock = StallClock()
        let first = clock.pass(.sleeps, at: 1.0)
        let second = clock.pass(.sleeps, at: 2.0)
        #expect(first == nil && second == nil)
        #expect(clock.last == 0)
    }

    @Test func awakeSumsTheTimeFromWakingToEachSleep() {
        #expect(StallClock().awake == 0)
        let clock = clock([(.woke, 10.0), (.timers, 10.01), (.sleeps, 10.5), (.woke, 20.0), (.sleeps, 20.25)])
        #expect(clock.awake == 0.75)
    }

    @Test func awakeStartsAtTheFirstPointSeenWhileAsleep() {
        #expect(clock([(.timers, 5.0), (.sleeps, 6.0)]).awake == 1.0)
        #expect(clock([(.sleeps, 1.0), (.sleeps, 2.0)]).awake == 0)
    }

    @Test func aWakeWithNoSleepSeenCountsAwakeOnlyUpToTheLastPoint() {
        let clock = clock([(.woke, 1.0), (.sources, 1.25), (.woke, 9.0), (.sleeps, 9.5)])
        #expect(clock.awake == 0.75)
    }

    @Test func aWakeWithNoSleepSeenAnswersNoStallAndTheNextGapRunsFromIt() {
        var clock = clock([(.woke, 1.0), (.sources, 1.25)])
        let hidden = clock.pass(.woke, at: 9.0)
        let next = clock.pass(.timers, at: 9.5)
        #expect(hidden == nil)
        #expect(next?.began == 9.0)
        #expect(next?.ms == 500)
    }

    @Test func awakeLeavesOutAStretchStillRunning() {
        #expect(clock([(.woke, 1.0), (.sleeps, 2.0), (.woke, 3.0), (.timers, 9.0)]).awake == 1.0)
    }
}
