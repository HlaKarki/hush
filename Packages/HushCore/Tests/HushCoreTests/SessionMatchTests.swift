import Foundation
import Testing
import HushCore

private func saved(_ pairs: [(String?, String)]) -> [SessionPage] {
    pairs.map { SessionPage(tab: $0.0, url: "https://\($0.1).test/") }
}

private func urls(_ hosts: [String]) -> [String] { hosts.map { "https://\($0).test/" } }

private func tabs(_ pairs: [(String, String)]) -> [String: String] {
    Dictionary(uniqueKeysWithValues: pairs.map { ($0.0, "https://\($0.1).test/") })
}

@Suite struct SessionMatchTests {
    @Test func pagesInTheSavedOrderTakeTheirOwnTabs() {
        let match = SessionMatch.tabs(saved: saved([("a", "one"), ("b", "two"), ("c", "three")]), restored: urls(["one", "two", "three"]),
                                      tabs: tabs([("a", "one"), ("b", "two"), ("c", "three")]))
        #expect(match == ["a", "b", "c"])
    }

    @Test func pagesInAnotherOrderFindTheirTabsByAddress() {
        let match = SessionMatch.tabs(saved: saved([("a", "one"), ("b", "two"), ("c", "three")]), restored: urls(["three", "one", "two"]),
                                      tabs: tabs([("a", "one"), ("b", "two"), ("c", "three")]))
        #expect(match == ["c", "a", "b"])
    }

    @Test func twoTabsOnOneAddressEachGetOnePage() {
        let match = SessionMatch.tabs(saved: saved([("a", "one"), ("b", "one"), ("c", "two")]), restored: urls(["one", "one", "two"]),
                                      tabs: tabs([("a", "one"), ("b", "one"), ("c", "two")]))
        #expect(match == ["a", "b", "c"])
    }

    // A page ahead of its place must not take the tab that the page at that place matches.
    @Test func aPageAtItsOwnPlaceWinsOverAnEarlierPageOnTheSameAddress() {
        let match = SessionMatch.tabs(saved: saved([("a", "two"), ("b", "one"), ("c", "one")]), restored: urls(["one", "one", "two"]),
                                      tabs: tabs([("a", "two"), ("b", "one"), ("c", "one")]))
        #expect(match == ["c", "b", "a"])
    }

    @Test func aPageThatWasNoTabGetsNone() {
        let match = SessionMatch.tabs(saved: saved([("a", "one"), (nil, "peek"), ("b", "two")]), restored: urls(["one", "peek", "two"]),
                                      tabs: tabs([("a", "one"), ("b", "two")]))
        #expect(match == ["a", nil, "b"])
    }

    @Test func aTabThatLeftTheListGetsNoPage() {
        let match = SessionMatch.tabs(saved: saved([("a", "one"), ("b", "two")]), restored: urls(["one", "two"]), tabs: tabs([("b", "two")]))
        #expect(match == [nil, "b"])
    }

    @Test func aTabWhoseAddressChangedSinceTheQuitGetsNoPage() {
        let match = SessionMatch.tabs(saved: saved([("a", "one"), ("b", "two")]), restored: urls(["one", "two"]),
                                      tabs: tabs([("a", "elsewhere"), ("b", "two")]))
        #expect(match == [nil, "b"])
    }

    @Test func aMissingPageShiftsTheRestWithoutMixingThemUp() {
        let match = SessionMatch.tabs(saved: saved([("a", "one"), ("b", "two"), ("c", "three")]), restored: urls(["one", "three"]),
                                      tabs: tabs([("a", "one"), ("b", "two"), ("c", "three")]))
        #expect(match == ["a", "c"])
    }

    @Test func aPageNobodySavedGetsNone() {
        let match = SessionMatch.tabs(saved: saved([("a", "one")]), restored: urls(["one", "extra", "one"]), tabs: tabs([("a", "one")]))
        #expect(match == ["a", nil, nil])
    }

    @Test func aPageOnAnotherAddressThanItsPlaceSavedGetsNone() {
        let match = SessionMatch.tabs(saved: saved([("a", "one"), ("b", "two")]), restored: urls(["one", "moved"]), tabs: tabs([("a", "one"), ("b", "two")]))
        #expect(match == ["a", nil])
    }

    @Test func aSavedSessionReadsBackFromTabsJSON() throws {
        var file = TabsFile()
        file.sessions = ["general": SavedSession(window: 42, pages: [SessionPage(tab: "a", url: "https://one.test/"), SessionPage(tab: nil, url: "https://peek.test/")])]
        let back = try JSONDecoder().decode(TabsFile.self, from: JSONEncoder().encode(file))
        #expect(back.sessions == file.sessions)
        let old = try JSONDecoder().decode(TabsFile.self, from: Data(#"{"version":1,"spaces":{}}"#.utf8))
        #expect(old.sessions == nil)
    }
}
