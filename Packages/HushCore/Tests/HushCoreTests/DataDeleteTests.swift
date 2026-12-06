import Foundation
import Testing
@testable import HushCore

struct DataDeleteTests {
    @Test func startsWithTheLastHourOfHistoryAndCache() {
        let pick = DataDelete()
        #expect(pick.range == .hour)
        #expect(pick.history && !pick.cookies && pick.cache)
        #expect(!pick.isEmpty)
        #expect(pick.toast == "Deleted the last hour of history and cached files")
    }

    @Test func listsTheRangesShortestFirst() {
        #expect(DataDelete.Range.allCases.map(\.title) == ["Last Hour", "Last 24 Hours", "Last 7 Days", "Last 4 Weeks", "All Time"])
    }

    @Test func eachRangeStartsThatLongBeforeNowAndAllTimeHasNoStart() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let back: [DataDelete.Range: TimeInterval] = [.hour: 3600, .day: 86400, .week: 604_800, .month: 2_419_200]
        for (range, seconds) in back {
            #expect(range.start(from: now) == now.addingTimeInterval(-seconds))
        }
        #expect(DataDelete.Range.all.start(from: now) == nil)
    }

    @Test func theToastNamesTheRangeAndEveryKindThatWent() {
        let ranges: [DataDelete.Range: String] = [.hour: "the last hour of", .day: "the last 24 hours of", .week: "the last 7 days of",
                                                  .month: "the last 4 weeks of", .all: "all"]
        let kinds: [(history: Bool, cookies: Bool, cache: Bool, words: String)] = [
            (true, false, false, "history"),
            (false, true, false, "cookies and site data"),
            (false, false, true, "cached files"),
            (true, true, false, "history, cookies and site data"),
            (true, false, true, "history and cached files"),
            (false, true, true, "cookies, site data and cached files"),
            (true, true, true, "history, cookies, site data and cached files"),
        ]
        #expect(ranges.count == DataDelete.Range.allCases.count)
        for range in DataDelete.Range.allCases {
            for kind in kinds {
                let pick = DataDelete(range: range, history: kind.history, cookies: kind.cookies, cache: kind.cache)
                #expect(!pick.isEmpty)
                #expect(pick.toast == "Deleted \(ranges[range]!) \(kind.words)")
            }
        }
        #expect(DataDelete(range: .all, history: true, cookies: true, cache: true).toast == "Deleted all history, cookies, site data and cached files")
        #expect(DataDelete(range: .week, history: false, cookies: true, cache: false).toast == "Deleted the last 7 days of cookies and site data")
    }

    @Test func nothingPickedIsEmptyAndHasNoToastInAnyRange() {
        for range in DataDelete.Range.allCases {
            let pick = DataDelete(range: range, history: false, cookies: false, cache: false)
            #expect(pick.isEmpty)
            #expect(pick.toast == nil)
        }
    }

    @Test func theScopeLineNamesEverySpaceOnTheProfile() {
        #expect(DataDelete.scope(["General"]) == "Deletes from General.")
        #expect(DataDelete.scope(["Campus", "General"]) == "Deletes from Campus and General, which share a profile.")
        #expect(DataDelete.scope(["General", "Campus", "Sam"]) == "Deletes from General, Campus and Sam, which share a profile.")
    }
}
