import Foundation
import Testing
import HushCore

private func tab(_ id: String) -> Tab { Tab(id: id, url: "https://\(id).test/") }

private func ids(_ json: Any?) -> [String]? { (json as? [[String: Any]])?.compactMap { $0["id"] as? String } }

@Suite struct FavoriteTests {
    // A Space made from another starts with its pinned tabs and folders, each a new tab back on its pinned page.
    // The window shows every Space's favorites, so a copy that held them would show each tile twice.
    @Test func aPinnedCopyHasThePinnedTabsAndFoldersAsNewTabs() throws {
        var tabs = TabList(pinned: [tab("p"), tab("q")], open: [tab("o"), tab("f"), tab("x")], active: "o")
        _ = tabs.move("f", to: .favorite(0))
        let work = tabs.addFolder(id: "work", name: "Work", in: nil, at: 1)
        _ = tabs.moveToFolder("q", work)
        _ = tabs.rename("p", to: "Mine")
        tabs.update("p", url: "https://away.test/", title: "Away")
        _ = tabs.makeSplit(["o", "x"])
        tabs.archive("x", limit: 50)
        let copy = tabs.pinnedCopy()
        #expect(copy.favorites.isEmpty)
        #expect(copy.pinned.map(\.url) == ["https://p.test/", "https://q.test/"])
        #expect(copy.pinned.map(\.label)[0] == "Mine")
        #expect(copy.folders.map(\.name) == ["Work"])
        #expect(copy.folders.first?.tabs.map(\.url) == ["https://q.test/"])
        #expect(Set(copy.itemIDs).isDisjoint(with: tabs.itemIDs))
        #expect(copy.open.isEmpty && copy.archived.isEmpty && copy.splits.isEmpty && copy.active == nil)
    }

    // An older Hush reads only the flat list, so each favorite still loads there as a pinned tab.
    @Test func favoritesRoundTripAndLeadTheFlatPinnedList() throws {
        var tabs = TabList(pinned: [tab("p")], open: [tab("o"), tab("f")])
        let ok1 = tabs.move("f", to: .favorite(0))
        #expect(ok1)
        let ok2 = tabs.move("o", to: .favorite(0))
        #expect(ok2)
        #expect(tabs.favorites.map(\.id) == ["o", "f"])
        let data = try JSONEncoder().encode(tabs)
        let back = try JSONDecoder().decode(TabList.self, from: data)
        #expect(back == tabs)
        let flat = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(ids(flat?["pinned"]) == ["o", "f", "p"])
        #expect(flat?["favorites"] as? [String] == ["o", "f"])
    }

    @Test func aFileWithoutFavoritesLoadsNoneAndSavesWithoutTheKey() throws {
        let old = #"{"pinned":[{"id":"p","url":"https://p.test/"}],"open":[]}"#
        let tabs = try JSONDecoder().decode(TabList.self, from: Data(old.utf8))
        #expect(tabs.favorites.isEmpty)
        #expect(tabs.shelfLines().map(\.id) == ["p"])
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(tabs)) as? [String: Any]
        #expect(saved?["favorites"] == nil)
    }

    @Test func aFavoritesListWithUnknownRepeatedOrFoldedIdsKeepsEachTabOnce() throws {
        let file = #"{"pinned":[{"id":"f","url":"https://f.test/"},{"id":"p","url":"https://p.test/"}],"#
            + #""favorites":["gone","f","f"],"folders":[{"id":"x","name":"X","collapsed":false,"items":["f"]}],"open":[]}"#
        let tabs = try JSONDecoder().decode(TabList.self, from: Data(file.utf8))
        #expect(tabs.favorites.map(\.id) == ["f"])
        #expect(tabs.shelfLines().map(\.id) == ["x", "p"])
        #expect(tabs.pinned.map(\.id) == ["f", "p"])
    }

    @Test func aTabMovedInPinsGetsAHomeAndLeavesItsSplit() {
        var tabs = TabList(open: [tab("a"), tab("b"), tab("c")])
        tabs.join("b", beside: "a", after: true)
        let ok = tabs.move("a", to: .favorite(.max))
        #expect(ok)
        #expect(tabs.isFavorite("a"))
        #expect(tabs.isPinned("a"))
        #expect(tabs.tab("a")?.home == "https://a.test/")
        #expect(tabs.splits.isEmpty)
        #expect(tabs.order.map(\.id) == ["a", "b", "c"])
        let joinedOnto = tabs.join("c", beside: "a", after: true)
        #expect(!joinedOnto)
        let joinedFrom = tabs.join("a", beside: "c", after: true)
        #expect(!joinedFrom)
        #expect(tabs.splits.isEmpty)
    }

    @Test func aFavoriteMovesOutToThePinnedOrOpenTabs() {
        var tabs = TabList(pinned: [tab("p")], open: [tab("f")])
        tabs.move("f", to: .favorite(0))
        tabs.insert(tab("n"), pinned: true, at: 0)
        #expect(tabs.pinned.map(\.id) == ["f", "n", "p"])
        let ok1 = tabs.move("f", to: .pinned(folder: nil, index: 0))
        #expect(ok1)
        #expect(tabs.favorites.isEmpty)
        #expect(tabs.pinned.map(\.id) == ["f", "n", "p"])
        #expect(tabs.tab("f")?.home == "https://f.test/")
        tabs.move("f", to: .favorite(0))
        let ok2 = tabs.move("f", to: .open(0))
        #expect(ok2)
        #expect(tabs.open.map(\.id) == ["f"])
        #expect(tabs.tab("f")?.home == nil)
    }

    @Test func aFolderNeverBecomesAFavorite() {
        var tabs = TabList(pinned: [tab("p")])
        let folder = tabs.addFolder(id: "x", name: "X", in: nil, at: 0)
        let ok = tabs.move(folder, to: .favorite(0))
        #expect(!ok)
        #expect(tabs.favorites.isEmpty)
        #expect(tabs.folder("x") != nil)
    }

    @Test func aFavoriteAwayFromHomeGoesBackAndStepsFirst() {
        var tabs = TabList(pinned: [tab("p")], open: [tab("o"), tab("f")])
        tabs.move("f", to: .favorite(0))
        tabs.update("f", url: "https://f.test/inbox", title: "Inbox")
        #expect(tabs.isAway("f"))
        let ok = tabs.goHome("f")
        #expect(ok)
        #expect(tabs.tab("f")?.url == "https://f.test/")
    }
}
