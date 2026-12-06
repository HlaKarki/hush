import Foundation
import Testing
import HushCore

@Suite struct SleepPolicyTests {
    private let hour: TimeInterval = 3600

    @Test func anOpenTabSleepsAfterAnHourAndAKeptOneAfterFour() {
        #expect(SleepPolicy.limit(kind: .open, pressure: .normal, override: nil) == hour)
        #expect(SleepPolicy.limit(kind: .kept, pressure: .normal, override: nil) == 4 * hour)
    }

    @Test func warningCutsAnOpenTabToTenMinutesAndAKeptOneToAnHour() {
        #expect(SleepPolicy.limit(kind: .open, pressure: .warning, override: nil) == 600)
        #expect(SleepPolicy.limit(kind: .kept, pressure: .warning, override: nil) == hour)
    }

    @Test func criticalCutsAnOpenTabToAMinuteAndAKeptOneToTen() {
        #expect(SleepPolicy.limit(kind: .open, pressure: .critical, override: nil) == 60)
        #expect(SleepPolicy.limit(kind: .kept, pressure: .critical, override: nil) == 600)
    }

    @Test func anOverrideIsTheLimitForEveryKindAtNormal() {
        #expect(SleepPolicy.limit(kind: .open, pressure: .normal, override: 5) == 5)
        #expect(SleepPolicy.limit(kind: .kept, pressure: .normal, override: 5) == 5)
        #expect(SleepPolicy.limit(kind: .kept, pressure: .normal, override: 90_000) == 90_000)
    }

    @Test func underPressureTheSmallerOfTheOverrideAndThePressureLimitWins() {
        #expect(SleepPolicy.limit(kind: .open, pressure: .warning, override: 5) == 5)
        #expect(SleepPolicy.limit(kind: .open, pressure: .warning, override: 90_000) == 600)
        #expect(SleepPolicy.limit(kind: .kept, pressure: .critical, override: 120) == 120)
    }

    @Test func theKernelsBitsNameTheLevel() {
        #expect([1, 2, 4, 6, 0].map { SleepPolicy.Pressure(bits: $0) } == [.normal, .warning, .critical, .critical, .normal])
    }

    @Test func whatIsLeftCountsDownAndStopsAtZero() {
        #expect(SleepPolicy.remaining(limit: 600, hiddenFor: 100) == 500)
        #expect(SleepPolicy.remaining(limit: 600, hiddenFor: 600) == 0)
        #expect(SleepPolicy.remaining(limit: 600, hiddenFor: 5000) == 0)
    }

    @Test func aRefusedTabRetriesWithinTenMinutes() {
        #expect(SleepPolicy.retry(limit: 4 * hour) == 600)
        #expect(SleepPolicy.retry(limit: 60) == 60)
        #expect(SleepPolicy.retry(limit: 1) == 1)
    }
}
