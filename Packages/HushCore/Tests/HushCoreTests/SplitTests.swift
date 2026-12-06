import Foundation
import Testing
import HushCore

private func list(pinned: [String] = [], open: [String] = [], splits: [[String]] = []) -> TabList {
    TabList(pinned: pinned.map { Tab(id: $0, url: "https://\($0).test/") },
            open: open.map { Tab(id: $0, url: "https://\($0).test/") }, splits: splits)
}

@Suite struct SplitTests {
    @Test func aJoinPutsTheTabRightAfterTheAnchor() {
        var tabs = list(open: ["a", "b", "c"])
        let joined1 = tabs.join("c", to: "a")
        #expect(joined1)
        #expect(tabs.open.map(\.id) == ["a", "c", "b"])
        #expect(tabs.splits == [["a", "c"]])
        #expect(tabs.split(of: "c") == ["a", "c"])
        #expect(tabs.split(of: "b") == nil)
    }

    @Test func aSplitGrowsAfterItsLastTabAndHoldsFour() {
        var tabs = list(open: ["a", "b", "c", "d", "e"])
        let grew = ["e", "d", "c"].map { tabs.join($0, to: "a") }
        #expect(grew == [true, true, true])
        #expect(tabs.splits == [["a", "e", "d", "c"]])
        #expect(tabs.open.map(\.id) == ["a", "e", "d", "c", "b"])
        let joined2 = tabs.join("b", to: "e")
        #expect(!joined2)
        #expect(tabs.splits == [["a", "e", "d", "c"]])
    }

    @Test func pickedTabsSplitInSidebarOrderOutOfAnOlderSplit() {
        var tabs = list(open: ["a", "b", "c", "d", "e"], splits: [["c", "d"]])
        let made = tabs.makeSplit(["e", "a", "c"])
        #expect(made)
        #expect(tabs.splits == [["a", "c", "e"]])
        #expect(tabs.open.map(\.id) == ["a", "c", "e", "b", "d"])
        let before = tabs
        let one = tabs.makeSplit(["b"])
        let five = tabs.makeSplit(["a", "b", "c", "d", "e"])
        let unknown = tabs.makeSplit(["b", "z"])
        #expect(!one && !five && !unknown)
        #expect(tabs == before)
    }

    @Test func aDropPutsTheTabOnThatSideOfItsTarget() {
        var tabs = list(pinned: ["p"], open: ["a", "b", "c", "x"])
        let before = tabs.join("c", beside: "a", after: false)
        #expect(before)
        #expect(tabs.open.map(\.id) == ["c", "a", "b", "x"])
        #expect(tabs.splits == [["c", "a"]])
        let after = tabs.join("x", beside: "c", after: true)
        #expect(after)
        #expect(tabs.open.map(\.id) == ["c", "x", "a", "b"])
        #expect(tabs.splits == [["c", "x", "a"]])
        let pinned = tabs.join("b", beside: "p", after: false)
        #expect(pinned)
        #expect(tabs.pinned.map(\.id) == ["b", "p"])
        #expect(tabs.splits == [["c", "x", "a"], ["b", "p"]])
    }

    @Test func aJoinRefusesItselfAMissingTabAndAMember() {
        var tabs = list(open: ["a", "b"], splits: [["a", "b"]])
        let before = tabs
        let joined3 = tabs.join("a", to: "a")
        #expect(!joined3)
        let joined4 = tabs.join("x", to: "a")
        #expect(!joined4)
        let joined5 = tabs.join("a", to: "x")
        #expect(!joined5)
        let joined6 = tabs.join("b", to: "a")
        #expect(!joined6)
        #expect(tabs == before)
    }

    @Test func aSplitWithAPinnedTabIsPinned() {
        var tabs = list(pinned: ["p", "q"], open: ["a", "b"])
        let joined7 = tabs.join("a", to: "p")
        #expect(joined7)
        #expect(tabs.pinned.map(\.id) == ["p", "a", "q"])
        #expect(tabs.pinned[1].home == "https://a.test/")
        #expect(tabs.open.map(\.id) == ["b"])

        var other = list(pinned: ["p", "q"], open: ["a", "b"])
        let joined8 = other.join("p", to: "a")
        #expect(joined8)
        #expect(other.pinned.map(\.id) == ["q", "a", "p"])
        #expect(other.open.map(\.id) == ["b"])
        #expect(other.splits == [["a", "p"]])
    }

    @Test func aTabFromAnotherSplitLeavesIt() {
        var tabs = list(open: ["a", "b", "c", "d"], splits: [["a", "b"], ["c", "d"]])
        let joined9 = tabs.join("c", to: "a")
        #expect(joined9)
        #expect(tabs.open.map(\.id) == ["a", "b", "c", "d"])
        #expect(tabs.splits == [["a", "b", "c"]])
    }

    @Test func separatingAnEndTabLeavesItInPlaceAndAMiddleOneMovesAfter() {
        var tabs = list(open: ["a", "b", "c", "x"], splits: [["a", "b", "c"]])
        tabs.separate("b")
        #expect(tabs.open.map(\.id) == ["a", "c", "b", "x"])
        #expect(tabs.splits == [["a", "c"]])
        tabs.separate("a")
        #expect(tabs.open.map(\.id) == ["a", "c", "b", "x"])
        #expect(tabs.splits == [])
    }

    @Test func dissolvingKeepsTheOrder() {
        var tabs = list(open: ["a", "b", "c"], splits: [["a", "b", "c"]])
        tabs.dissolve("c")
        #expect(tabs.splits == [])
        #expect(tabs.open.map(\.id) == ["a", "b", "c"])
    }

    @Test func removingAMemberShrinksTheSplitAndOneLeftIsAPlainTab() {
        var tabs = list(open: ["a", "b", "c"], splits: [["a", "b", "c"]])
        tabs.remove("b")
        #expect(tabs.splits == [["a", "c"]])
        tabs.remove("a")
        #expect(tabs.splits == [])
        #expect(tabs.open.map(\.id) == ["c"])
    }

    @Test func aMembersNeighborIsItsPartner() {
        let tabs = list(open: ["x", "a", "b", "c", "y"], splits: [["a", "b", "c"]])
        let lately = ["y", "x", "c", "b", "a"]
        #expect(tabs.next(after: "a", lately: lately) == "b")
        #expect(tabs.next(after: "b", lately: lately) == "c")
        #expect(tabs.next(after: "c", lately: lately) == "b")
        #expect(tabs.next(after: "x", lately: lately) == "y")
        #expect(tabs.next(after: "a", skipping: ["a", "b", "c"], lately: lately) == "y")
    }

    @Test func pinningAMemberMovesTheWholeSplit() {
        var tabs = list(pinned: ["p"], open: ["a", "b", "c"], splits: [["b", "c"]])
        tabs.active = "c"
        tabs.togglePin("c")
        #expect(tabs.pinned.map(\.id) == ["p", "b", "c"])
        #expect(tabs.open.map(\.id) == ["a"])
        #expect(tabs.splits == [["b", "c"]])
        #expect(tabs.active == "c")
        tabs.togglePin("b")
        #expect(tabs.pinned.map(\.id) == ["p"])
        #expect(tabs.open.map(\.id) == ["b", "c", "a"])
        #expect(tabs.splits == [["b", "c"]])
    }

    @Test func aCopyOrAReopenNeverLandsInsideASplit() {
        var tabs = list(open: ["a", "b", "c"], splits: [["a", "b"]])
        tabs.insert(Tab(id: "a2", url: "https://a.test/"), below: "a")
        #expect(tabs.open.map(\.id) == ["a", "b", "a2", "c"])
        tabs.insert(Tab(id: "r", url: "https://r.test/"), pinned: false, at: 1)
        #expect(tabs.open.map(\.id) == ["a", "b", "r", "a2", "c"])
        tabs.insert(Tab(id: "s", url: "https://s.test/"), pinned: false, at: 0)
        #expect(tabs.open.first?.id == "s")
        #expect(tabs.splits == [["a", "b"]])
    }

    @Test func movingAMemberTakesItOut() {
        var tabs = list(open: ["a", "b", "c"], splits: [["a", "b"]])
        tabs.move("a", to: .open(2))
        #expect(tabs.open.map(\.id) == ["b", "c", "a"])
        #expect(tabs.splits == [])
    }

    @Test func savedSplitsRoundTripAndBrokenOnesDrop() throws {
        let tabs = list(pinned: ["p", "q"], open: ["a", "b", "c", "d"], splits: [["p", "q"], ["b", "c"]])
        let data = try JSONEncoder().encode(tabs)
        #expect(try JSONDecoder().decode(TabList.self, from: data) == tabs)

        let broken = """
        {"pinned": [{"id": "p", "url": "https://p.test/"}],
         "open": [{"id": "a", "url": "https://a.test/"}, {"id": "b", "url": "https://b.test/"}, {"id": "c", "url": "https://c.test/"}],
         "splits": [["p", "a"], ["a", "c"], ["a", "x"], ["b"], ["b", "c"], ["c", "b"]]}
        """
        #expect(try JSONDecoder().decode(TabList.self, from: Data(broken.utf8)).splits == [["b", "c"]])
        let old = #"{"pinned": [], "open": [{"id": "a", "url": "https://a.test/"}]}"#
        #expect(try JSONDecoder().decode(TabList.self, from: Data(old.utf8)).splits == [])
    }
}
