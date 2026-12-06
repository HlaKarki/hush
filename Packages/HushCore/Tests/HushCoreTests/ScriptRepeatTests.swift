import Foundation
import Testing
import HushCore

@Suite struct ScriptRepeatTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private func script(_ every: ScriptRepeat?, ran: Date?, at: Int? = nil, created: Date? = nil, id: String = "s1") -> ScriptEntry {
        ScriptEntry(id: id, title: "Check grades", space: "campus", created: created ?? start, every: every, ran: ran, at: at)
    }

    private func due(_ scripts: [ScriptEntry], running: Set<String> = [], now: Date, hour: TimeInterval = 3600) -> [ScriptRepeat.Due] {
        ScriptRepeat.due(scripts, running: running, now: now, hour: hour, calendar: calendar)
    }

    @Test func anHourlyScriptIsDueOnceItsHourHasPassedAndNotBefore() {
        let hourly = [script(.hour, ran: start)]
        #expect(due(hourly, now: start + 3599).isEmpty)
        #expect(due(hourly, now: start + 3600) == [.init(id: "s1", ran: start + 3600)])
    }

    @Test func aRunALittleLateKeepsItsClock() {
        #expect(due([script(.hour, ran: start)], now: start + 3660) == [.init(id: "s1", ran: start + 3600)])
        #expect(due([script(.day, ran: date(10, 30, 9), at: 540)], now: date(10, 31, 9, 1)) == [.init(id: "s1", ran: date(10, 31, 9))])
    }

    @Test func anHourlyScriptMissedForHoursRunsOnceAndCountsFromNow() {
        let now = start + 2 * 3600 + 5
        #expect(due([script(.hour, ran: start)], now: now) == [.init(id: "s1", ran: now)])
    }

    @Test func aDailyScriptMissedForDaysRunsOnceAndKeepsItsTime() {
        #expect(due([script(.day, ran: date(11, 10, 9), at: 540)], now: date(11, 13, 14, 30)) == [.init(id: "s1", ran: date(11, 13, 9))])
    }

    @Test func aDailyScriptRunsAtItsLocalTimeAcrossADaylightSavingChange() throws {
        let next = try #require(ScriptRepeat.next([script(.day, ran: date(10, 31, 9), at: 540)], calendar: calendar))
        #expect(next == date(11, 1, 9))
        #expect(next.timeIntervalSince(date(10, 31, 9)) == 25 * 3600)
    }

    @Test func aWeeklyScriptRunsSevenDaysLaterAtItsTime() {
        let weekly = [script(.week, ran: date(11, 14, 9), at: 540)]
        #expect(ScriptRepeat.next(weekly, calendar: calendar) == date(11, 21, 9))
        #expect(due(weekly, now: date(11, 21, 8, 59)).isEmpty)
        #expect(due(weekly, now: date(11, 21, 9)) == [.init(id: "s1", ran: date(11, 21, 9))])
    }

    @Test func aScriptThatNeverRanCountsFromTheMinuteItWasSaved() {
        let saved = script(.day, ran: nil, created: date(11, 10, 15, 47, 30))
        #expect(due([saved], now: date(11, 11, 15, 46, 59)).isEmpty)
        #expect(due([saved], now: date(11, 11, 15, 47)) == [.init(id: "s1", ran: date(11, 11, 15, 47))])
    }

    @Test func aDailyOrWeeklyScriptWithNoTimeRunsAtTheMinuteItsClockStarted() {
        #expect(ScriptRepeat.at(script(.day, ran: date(11, 10, 15, 47, 30)), calendar: calendar) == 947)
        #expect(ScriptRepeat.at(script(.week, ran: date(11, 10, 15, 47), at: 540), calendar: calendar) == 540)
        #expect(ScriptRepeat.at(script(.day, ran: date(11, 10, 6, 5), at: 1440), calendar: calendar) == 365)
        #expect(ScriptRepeat.at(script(.hour, ran: date(11, 10, 9), at: 540), calendar: calendar) == nil)
        #expect(ScriptRepeat.at(script(nil, ran: nil), calendar: calendar) == nil)
    }

    @Test func aSlotThatComesWhileTheLastRunStillRunsIsSkippedAndItsClockMovesOn() {
        let scripts = [script(.hour, ran: start), script(nil, ran: start, id: "s2")]
        #expect(due(scripts, running: ["s1"], now: start + 3600) == [.init(id: "s1", ran: start + 3600, skipped: true)])
        #expect(due([script(.day, ran: date(11, 10, 9), at: 540)], running: ["s1"], now: date(11, 11, 9))
            == [.init(id: "s1", ran: date(11, 11, 9), skipped: true)])
    }

    @Test func theTimerWakesForTheSoonestScriptThatRepeats() {
        let scripts = [script(.day, ran: date(11, 10, 9), at: 540), script(.hour, ran: date(11, 11, 8, 30), id: "s2"),
                       script(nil, ran: start, id: "s3")]
        #expect(ScriptRepeat.next(scripts, calendar: calendar) == date(11, 11, 9))
        #expect(ScriptRepeat.next(scripts, hour: 2, calendar: calendar) == date(11, 11, 8, 30, 2))
        #expect(ScriptRepeat.next([script(nil, ran: start)], calendar: calendar) == nil)
    }

    @Test func theTestHourShortensOnlyEveryHour() {
        let scripts = [script(.hour, ran: start), script(.day, ran: start, id: "s2"), script(.week, ran: start, id: "s3")]
        #expect(due(scripts, now: start + 2, hour: 2).map(\.id) == ["s1"])
        #expect(due(scripts, now: start + 336, hour: 2).map(\.id) == ["s1"])
    }

    @Test func aPickStartsTheClockAtTheMinuteForADayOrWeek() {
        let now = date(11, 14, 15, 47, 30)
        #expect(ScriptRepeat.picked(.day, now: now, calendar: calendar) == .init(ran: date(11, 14, 15, 47), at: 947))
        #expect(ScriptRepeat.picked(.week, now: now, calendar: calendar) == .init(ran: date(11, 14, 15, 47), at: 947))
        #expect(ScriptRepeat.picked(.hour, now: now, calendar: calendar) == .init(ran: now, at: nil))
    }

    @Test func aTimePickTakesTheEarliestTurnAtThatTimeStillAhead() {
        let daily = script(.day, ran: date(11, 14, 6, 55), at: 415)
        #expect(ScriptRepeat.timed(daily, at: 480, now: date(11, 14, 7), calendar: calendar) == date(11, 13, 8))
        #expect(ScriptRepeat.timed(daily, at: 480, now: date(11, 14, 9), calendar: calendar) == date(11, 14, 8))
    }

    @Test func aWeeklyTimePickKeepsTheNextTurnsDay() {
        #expect(ScriptRepeat.timed(script(.week, ran: date(11, 14, 15, 47), at: 947), at: 540, now: date(11, 14, 16), calendar: calendar)
            == date(11, 14, 9))
        #expect(ScriptRepeat.timed(script(.week, ran: date(11, 14, 7, 59), at: 479), at: 540, now: date(11, 14, 8), calendar: calendar)
            == date(11, 7, 9))
        #expect(ScriptRepeat.timed(script(.hour, ran: date(11, 14, 8)), at: 540, now: date(11, 14, 9), calendar: calendar) == nil)
    }

    @Test func eachPickHasAMenuTitleAndTheBarRowNamesItsTime() {
        #expect(ScriptRepeat.allCases.map(\.title) == ["Every Hour", "Every Day", "Every Week"])
        #expect(ScriptRepeat.detail(script(nil, ran: nil), calendar: calendar) == "Script")
        #expect(ScriptRepeat.detail(script(.hour, ran: date(11, 14, 9)), calendar: calendar) == "Script, every hour")
        #expect(ScriptRepeat.detail(script(.day, ran: date(11, 14, 9), at: 540), calendar: calendar) == "Script, every day at 9:00\u{202F}AM")
        #expect(ScriptRepeat.detail(script(.week, ran: date(11, 14, 15, 47), at: 947), calendar: calendar)
            == "Script, every Saturday at 3:47\u{202F}PM")
        #expect(ScriptRepeat.clock(0, calendar: calendar) == "12:00\u{202F}AM")
    }
}
