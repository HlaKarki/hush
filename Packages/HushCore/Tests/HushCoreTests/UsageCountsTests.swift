import Foundation
import HushCore
import Testing

struct UsageCountsTests {
    @Test func addCountsEachActionPerDay() {
        var usage = UsageCounts()
        usage.add("newTab:", day: "2026-12-02")
        usage.add("newTab:", day: "2026-12-02")
        usage.add("toggleSidebar:", day: "2026-12-02")
        usage.add("newTab:", day: "2026-12-03")
        #expect(usage.days["2026-12-02"] == ["newTab:": 2, "toggleSidebar:": 1])
        #expect(usage.days["2026-12-03"] == ["newTab:": 1])
    }

    @Test func addDropsTheOldestDaysPastTheLimit() {
        var usage = UsageCounts()
        for day in 1...3 { usage.add("newTab:", day: "2026-12-0\(day)", keep: 2) }
        #expect(usage.days.keys.sorted() == ["2026-12-02", "2026-12-03"])
    }

    @Test func roundTripsThroughJSON() throws {
        var usage = UsageCounts()
        usage.add("newTab:", day: "2026-12-02")
        let data = try JSONEncoder().encode(usage)
        #expect(try JSONDecoder().decode(UsageCounts.self, from: data) == usage)
    }
}
