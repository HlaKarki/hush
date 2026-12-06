import Testing
import HushCore

@Suite struct TabSwitcherTests {
    @Test func recentTabsComeFirstThenTheSidebarOrder() {
        var recent = RecentTabs()
        recent.visit("c")
        recent.visit("a")
        #expect(recent.order(of: ["a", "b", "c", "d"], limit: 5) == ["a", "c", "b", "d"])
        recent.visit("c")
        #expect(recent.order(of: ["a", "b", "c", "d"], limit: 3) == ["c", "a", "b"])
        #expect(recent.order(of: ["b", "c"], limit: 5) == ["c", "b"])
    }

    @Test func recentTabsKeepTheLatestTwenty() {
        var recent = RecentTabs()
        let ids = (0..<25).map { "t\($0)" }
        for id in ids { recent.visit(id) }
        #expect(recent.order(of: ids, limit: 25) == ids.suffix(20).reversed() + ids.prefix(5))
    }

    @Test func anotherSpacesTabsListOnlyOnceSeen() {
        var recent = RecentTabs()
        recent.visit("u1")
        recent.visit("a")
        #expect(recent.order(of: ["a", "b"], seenOnly: ["u1", "u2"], limit: 5) == ["a", "u1", "b"])
        recent.visit("u2")
        #expect(recent.order(of: ["a", "b"], seenOnly: ["u1", "u2"], limit: 5) == ["u2", "a", "u1", "b"])
        #expect(recent.order(of: ["a", "b"], seenOnly: ["u1"], limit: 2) == ["a", "u1"])
        #expect(recent.order(of: [], seenOnly: ["u1", "u2"], limit: 5) == ["u2", "u1"])
    }

    @Test func withNoTabShowingTheFirstPressPicksTheMostRecentTab() {
        var forward = TabSwitcher(["a", "b"], back: false, onCurrent: false)!
        #expect(forward.choice == "a")
        forward.step(back: false)
        #expect(forward.choice == "b")
        #expect(TabSwitcher(["a", "b"], back: true, onCurrent: false)?.choice == "b")
        #expect(TabSwitcher(["a"], back: false, onCurrent: false)?.choice == "a")
        #expect(TabSwitcher([], back: false, onCurrent: false) == nil)
        #expect(TabSwitcher(["a"], back: false, onCurrent: true) == nil)
    }

    @Test func theFirstPressPicksTheLastTabAndStepsWrap() {
        #expect(TabSwitcher(["a"], back: false) == nil)
        var forward = TabSwitcher(["a", "b", "c"], back: false)!
        #expect(forward.choice == "b")
        forward.step(back: false)
        #expect(forward.choice == "c")
        forward.step(back: false)
        #expect(forward.choice == "a")
        forward.step(back: true)
        #expect(forward.choice == "c")
        var back = TabSwitcher(["a", "b", "c"], back: true)!
        #expect(back.choice == "c")
        back.step(back: true)
        #expect(back.choice == "b")
        #expect(back.selected == 1)
    }
}
