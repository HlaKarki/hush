import Foundation
import Testing
import HushCore

@Suite struct ChatHistoryTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    // The dates are read in the calendar's own zone, so a check never cares what the Mac's zone is.
    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func item(_ name: String, _ title: String? = nil, used: Date, pinned: Bool = false, mark: ChatHistory.Mark? = nil,
                      order: ChatOrder.Group = .finished) -> ChatHistory.Item {
        ChatHistory.Item(name: name, title: title ?? name, used: used, pinned: pinned, mark: mark, order: order)
    }

    private var now: Date { date(2026, 11, 27, 12, 0) }

    @Test func aPinFromLastWeekSitsInPinnedAndAnEmptyGroupShowsNothing() {
        let pin = item("pin", used: date(2026, 11, 20, 9, 0), pinned: true)
        let morning = item("morning", used: date(2026, 11, 27, 0, 10))
        let groups = ChatHistory.groups([morning, pin], now: now, calendar: calendar)
        #expect(groups.map(\.title) == ["Pinned", "Today"])
        #expect(groups[0].items.map(\.name) == ["pin"])
        #expect(groups[1].items.map(\.name) == ["morning"])
        #expect(ChatHistory.groups([], now: now, calendar: calendar).isEmpty)
    }

    @Test func midnightTenTodayAndFiveToMidnightYesterdayFallEitherSideOfTheDay() {
        let today = item("today", used: date(2026, 11, 27, 0, 10))
        let yesterday = item("yesterday", used: date(2026, 11, 26, 23, 50))
        let earlier = item("earlier", used: date(2026, 11, 25, 23, 55))
        let groups = ChatHistory.groups([earlier, yesterday, today], now: now, calendar: calendar)
        #expect(groups.map(\.title) == ["Today", "Yesterday", "Earlier"])
        #expect(groups.map { $0.items.map(\.name) } == [["today"], ["yesterday"], ["earlier"]])
    }

    // 00:10 in New York is 04:10 UTC, so a UTC calendar would put the first chat on the same day as the second.
    @Test func theDayComesFromTheGivenCalendarsZoneNotUTC() {
        let late = item("late", used: date(2026, 11, 27, 0, 10))
        let before = item("before", used: date(2026, 11, 26, 23, 50))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let groups = ChatHistory.groups([late, before], now: now, calendar: utc)
        #expect(groups.map(\.title) == ["Today"])
        #expect(groups[0].items.map(\.name) == ["late", "before"])
    }

    @Test func eachGroupRunsRunningThenNeedsYouThenTheRestNewestFirst() {
        let items = [
            item("old done", used: date(2026, 11, 27, 8, 0)),
            item("check while running", used: date(2026, 11, 27, 9, 0), mark: .check, order: .running),
            item("running", used: date(2026, 11, 27, 10, 0), mark: .running, order: .running),
            item("needs you", used: date(2026, 11, 27, 11, 0), mark: .needsYou, order: .needsYou),
            item("new done", used: date(2026, 11, 27, 11, 30), mark: .unread),
        ]
        let groups = ChatHistory.groups(items, now: now, calendar: calendar)
        #expect(groups.map(\.title) == ["Today"])
        #expect(groups[0].items.map(\.name) == ["running", "check while running", "needs you", "new done", "old done"])
    }

    @Test func aPinnedChatKeepsChatOrdersRuleInsidePinned() {
        let items = [
            item("done pin", used: date(2026, 11, 20, 8, 0), pinned: true),
            item("running pin", used: date(2026, 11, 19, 8, 0), pinned: true, mark: .running, order: .running),
        ]
        let groups = ChatHistory.groups(items, now: now, calendar: calendar)
        #expect(groups.map(\.title) == ["Pinned"])
        #expect(groups[0].items.map(\.name) == ["running pin", "done pin"])
    }

    // 2026-03-08 is 23 hours long in New York, so the day before is a calendar day, not 24 hours back.
    @Test func aDaylightSavingDayStillSplitsYesterdayFromEarlier() {
        let now = date(2026, 3, 9, 12, 0)
        let early = item("early", used: date(2026, 3, 8, 0, 30))
        let late = item("late", used: date(2026, 3, 8, 23, 30))
        let before = item("before", used: date(2026, 3, 7, 23, 30))
        let groups = ChatHistory.groups([early, late, before], now: now, calendar: calendar)
        #expect(groups.map(\.title) == ["Yesterday", "Earlier"])
        #expect(groups[0].items.map(\.name) == ["late", "early"])
        #expect(groups[1].items.map(\.name) == ["before"])
    }

    @Test func theFilterWantsEveryWordInAnyCase() {
        let items = [
            item("one", "Call with the SEO team", used: now),
            item("two", "Call about the budget", used: now),
            item("three", "seo notes", used: now),
        ]
        #expect(ChatHistory.filter(items, query: "SEO call").map(\.name) == ["one"])
        #expect(ChatHistory.filter(items, query: "  sEo   CALL ").map(\.name) == ["one"])
        #expect(ChatHistory.filter(items, query: "call").map(\.name) == ["one", "two"])
        #expect(ChatHistory.filter(items, query: "").map(\.name) == ["one", "two", "three"])
        #expect(ChatHistory.filter(items, query: "missing").isEmpty)
    }

    @Test func aFilteredDayKeepsItsOwnGroups() {
        let items = [
            item("a", "Budget today", used: date(2026, 11, 27, 9, 0)),
            item("b", "Budget yesterday", used: date(2026, 11, 26, 9, 0)),
        ]
        let groups = ChatHistory.groups(ChatHistory.filter(items, query: "budget"), now: now, calendar: calendar)
        #expect(groups.map(\.title) == ["Today", "Yesterday"])
    }
}
