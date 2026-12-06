import Testing
import HushCore

@Suite struct EmptyTabTests {
    private func tab(_ id: String, _ url: String, _ title: String = "") -> Tab { Tab(id: id, url: url, title: title) }

    @Test func closedTabsComeFirstThenArchivedOnesUpToFive() {
        let closed = [tab("c1", "https://a.com/"), tab("c2", "https://b.com/")]
        let archived = (1...5).map { tab("a\($0)", "https://x\($0).com/") }
        let rows = EmptyTab.recent(closed: closed, archived: archived)
        #expect(rows.map(\.id) == ["c1", "c2", "a1", "a2", "a3"])
        #expect(rows.map(\.kind) == [.closed, .closed, .archived, .archived, .archived])
    }

    @Test func anAddressShowsOnceAndABlankPageNever() {
        let closed = [tab("c1", "https://a.com/x#top"), tab("c2", "about:blank"), tab("c3", " ")]
        let archived = [tab("a1", "https://a.com/x"), tab("a2", "https://b.com/")]
        #expect(EmptyTab.recent(closed: closed, archived: archived).map(\.id) == ["c1", "a2"])
    }

    @Test func aRowShowsTheTitleElseTheAddressAndItsSiteWithoutWww() {
        let rows = EmptyTab.recent(closed: [tab("c1", "https://www.github.com/x", "Pulls")], archived: [tab("a1", "http://localhost/second")])
        #expect(rows.map(\.title) == ["Pulls", "http://localhost/second"])
        #expect(rows.map(\.site) == ["github.com", "localhost"])
        #expect(rows.map(\.url) == ["https://www.github.com/x", "http://localhost/second"])
    }
}
