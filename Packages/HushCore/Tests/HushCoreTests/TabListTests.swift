import Foundation
import Testing
import HushCore

private func list(pinned: [String] = [], open: [String] = []) -> TabList {
    TabList(pinned: pinned.map { Tab(id: $0, url: "https://\($0).test/") },
            open: open.map { Tab(id: $0, url: "https://\($0).test/") })
}

@Suite struct TabListTests {
    @Test func theNextTabIsTheOneUsedLastWhateverSitsBelow() {
        let tabs = list(pinned: ["p"], open: ["a", "b", "c"])
        #expect(tabs.next(after: "a", lately: ["a", "c", "b"]) == "c")
        #expect(tabs.next(after: "c", lately: ["c", "p", "a"]) == "p")
        #expect(tabs.next(after: "b", lately: ["b"]) == nil)
        #expect(list(open: ["a"]).next(after: "a", lately: ["a"]) == nil)
    }

    @Test func theNextTabSkipsTabsThatLeftTheList() {
        let tabs = list(pinned: ["p"], open: ["a", "b"])
        #expect(tabs.next(after: "a", lately: ["a", "gone", "b"]) == "b")
    }

    @Test func aGroupCloseSkipsTheTabsGoingWithIt() {
        let tabs = list(pinned: ["p"], open: ["a", "b", "c"])
        #expect(tabs.next(after: "a", skipping: ["a", "b"], lately: ["a", "b", "c"]) == "c")
        #expect(tabs.next(after: "b", skipping: ["b", "c"], lately: ["c", "b", "a"]) == "a")
        #expect(tabs.next(after: "c", skipping: ["p", "a", "b", "c"], lately: ["c", "p", "a", "b"]) == nil)
    }

    @Test func movingAcrossTheNewTabRowPinsAndUnpins() {
        var tabs = list(pinned: ["p"], open: ["a", "b"])
        tabs.move("b", to: .pinned(folder: nil, index: 0))
        #expect(tabs.pinned.map(\.id) == ["b", "p"])
        #expect(tabs.open.map(\.id) == ["a"])
        tabs.move("p", to: .open(1))
        #expect(tabs.pinned.map(\.id) == ["b"])
        #expect(tabs.open.map(\.id) == ["a", "p"])
    }

    @Test func aMoveKeepsTheActiveTabActive() {
        var tabs = list(open: ["a", "b", "c"])
        tabs.active = "a"
        tabs.move("a", to: .open(2))
        #expect(tabs.open.map(\.id) == ["b", "c", "a"])
        #expect(tabs.active == "a")
    }

    @Test func pinningAppendsAndUnpinningGoesToTheTopOfOpen() {
        var tabs = list(pinned: ["p"], open: ["a", "b"])
        tabs.togglePin("b")
        #expect(tabs.pinned.map(\.id) == ["p", "b"])
        tabs.togglePin("p")
        #expect(tabs.pinned.map(\.id) == ["b"])
        #expect(tabs.open.map(\.id) == ["p", "a"])
    }

    @Test func theTabsBelowAreTheOpenTabsUnderIt() {
        let tabs = list(pinned: ["p"], open: ["a", "b", "c"])
        #expect(tabs.below("a") == ["b", "c"])
        #expect(tabs.below("c") == [])
        #expect(tabs.below("p") == [])
        #expect(tabs.below("x") == [])
    }

    @Test func aNewTabLandsAfterTheOpenTabs() {
        var tabs = list(pinned: ["p"], open: ["a", "b"])
        tabs.open(Tab(id: "c", url: "https://c.test/"))
        #expect(tabs.open.map(\.id) == ["a", "b", "c"])
        tabs.place(Tab(id: "d", url: "https://d.test/"), pinned: false)
        #expect(tabs.open.map(\.id) == ["a", "b", "c", "d"])
        tabs.place(Tab(id: "q", url: "https://q.test/"), pinned: true)
        #expect(tabs.pinned.map(\.id) == ["p", "q"])
    }

    @Test func aCopyGoesRightUnderItsTabOrAfterTheOpenTabsForAPinnedOne() {
        var tabs = list(pinned: ["p"], open: ["a", "b"])
        tabs.insert(Tab(id: "a2", url: "https://a.test/"), below: "a")
        #expect(tabs.open.map(\.id) == ["a", "a2", "b"])
        tabs.insert(Tab(id: "p2", url: "https://p.test/"), below: "p")
        #expect(tabs.open.map(\.id) == ["a", "a2", "b", "p2"])
        #expect(tabs.pinned.map(\.id) == ["p"])
    }

    @Test func removeGivesTheIndexReopenNeeds() {
        var tabs = list(open: ["a", "b", "c"])
        tabs.active = "b"
        let removed = tabs.remove("b")
        #expect(removed?.index == 1)
        #expect(removed?.pinned == false)
        #expect(tabs.active == nil)
        tabs.insert(removed!.tab, pinned: false, at: removed!.index)
        #expect(tabs.open.map(\.id) == ["a", "b", "c"])
    }

    @Test func aNameShowsUntilItIsClearedAndTheUnchangedLabelSetsNone() {
        var tabs = TabList(open: [Tab(id: "a", url: "https://docs.test/", title: "Docs")])
        let untouched = tabs.rename("a", to: " Docs \n")
        #expect(!untouched)
        #expect(tabs.tab("a")?.name == nil)
        let named = tabs.rename("a", to: "  Notes \n")
        #expect(named)
        #expect(tabs.tab("a")?.name == "Notes")
        #expect(tabs.tab("a")?.label == "Notes")
        tabs.update("a", url: "https://docs.test/2", title: "Page Two")
        #expect(tabs.tab("a")?.label == "Notes")
        let cleared = tabs.rename("a", to: "   ")
        #expect(cleared)
        #expect(tabs.tab("a")?.name == nil)
        #expect(tabs.tab("a")?.label == "Page Two")
        let missing = tabs.rename("missing", to: "X")
        #expect(!missing)
        #expect(Tab(url: "https://bare.test/x").label == "bare.test")
    }

    @Test func theRowShowsATidiedTitleAndReturnOnItSetsNoName() {
        var tabs = TabList(open: [Tab(id: "a", url: "https://docs.test/x", title: "Budget - Docs")])
        #expect(tabs.tab("a")?.rowTitle == "Budget")
        let untouched = tabs.rename("a", to: "Budget")
        #expect(!untouched)
        #expect(tabs.tab("a")?.name == nil)
        let whole = tabs.rename("a", to: "Budget - Docs")
        #expect(whole)
        #expect(tabs.tab("a")?.rowTitle == "Budget - Docs")
    }

    @Test func aPinnedTabKeepsItsHomeThroughAReorderUntilUnpinned() {
        #expect(list(pinned: ["p"]).tab("p")?.home == "https://p.test/")
        var tabs = TabList(open: [Tab(id: "a", url: "https://mail.test/inbox", title: "Inbox")])
        tabs.togglePin("a")
        #expect(tabs.tab("a")?.home == "https://mail.test/inbox")
        #expect(tabs.tab("a")?.homeTitle == "Inbox")
        #expect(!tabs.isAway("a"))
        tabs.update("a", url: "https://mail.test/thread/1", title: "Thread")
        #expect(tabs.isAway("a"))
        tabs.open(Tab(id: "b", url: "https://b.test/"))
        tabs.togglePin("b")
        tabs.move("a", to: .pinned(folder: nil, index: 1))
        #expect(tabs.tab("a")?.home == "https://mail.test/inbox")

        let back = tabs.goHome("a")
        #expect(back)
        #expect(tabs.tab("a")?.url == "https://mail.test/inbox")
        #expect(tabs.tab("a")?.title == "Inbox")
        #expect(!tabs.isAway("a"))
        let again = tabs.goHome("a")
        #expect(!again)

        tabs.update("a", url: "https://mail.test/thread/2", title: "Other")
        let moved = tabs.setHome("a")
        #expect(moved)
        #expect(tabs.tab("a")?.home == "https://mail.test/thread/2")
        #expect(tabs.tab("a")?.homeTitle == "Other")
        #expect(!tabs.isAway("a"))

        tabs.update("a", url: "https://mail.test/thread/3", title: "Third")
        tabs.togglePin("a")
        #expect(tabs.tab("a")?.home == nil)
        #expect(tabs.tab("a")?.homeTitle == nil)
        #expect(!tabs.isAway("a"))
        let open = tabs.goHome("a")
        #expect(!open)
        #expect(tabs.tab("a")?.url == "https://mail.test/thread/3")
        #expect(!tabs.isAway("missing"))
    }

    @Test func aTabIsAwayWhenItsAddressLeftItsHome() throws {
        var tabs = TabList(open: [Tab(id: "a", url: "https://mail.test/inbox", title: "Inbox")])
        tabs.togglePin("a")
        let home = try #require(tabs.tab("a"))
        #expect(!tabs.isAway(home))
        tabs.update("a", url: "https://mail.test/thread/1", title: "Thread")
        let away = try #require(tabs.tab("a"))
        #expect(tabs.isAway(away) == tabs.isAway("a"))
        #expect(tabs.isAway(away))
        #expect(!tabs.isAway(Tab(id: "o", url: "https://o.test/")))
    }
}

@Suite struct TabStoreTests {
    private func file() -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "hushcore-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "tabs.json")
    }

    @Test func savedTabsComeBack() throws {
        let url = file()
        var tabs = list(pinned: ["p"], open: ["a"])
        tabs.active = "a"
        let saved = TabsFile(active: "campus", spaces: ["campus": tabs])
        try TabStore.save(saved, to: url)
        #expect(TabStore.load(from: url).file == saved)
    }

    @Test func aNameIsSavedAndANilOneStaysOut() throws {
        let url = file()
        let tabs = TabList(open: [Tab(id: "a", url: "https://a.test/", title: "A"), Tab(id: "b", url: "https://b.test/")])
        var named = tabs
        named.rename("a", to: "Mine")
        try TabStore.save(TabsFile(spaces: ["general": named]), to: url)
        #expect(TabStore.load(from: url).file.spaces["general"]?.tab("a")?.name == "Mine")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.components(separatedBy: "\"name\"").count == 2)
    }

    @Test func aPinnedTabSavedWithoutAHomeTakesItsURLAndAnOpenTabSavesNone() throws {
        let url = file()
        let json = #"{"version":1,"spaces":{"general":{"pinned":[{"id":"p","url":"https://p.test/x","title":"X"}],"open":[{"id":"a","url":"https://a.test/","home":"https://stale.test/"}]}}}"#
        try Data(json.utf8).write(to: url)
        let loaded = try #require(TabStore.load(from: url).file.spaces["general"])
        #expect(loaded.tab("p")?.home == "https://p.test/x")
        #expect(loaded.tab("p")?.homeTitle == "X")
        #expect(loaded.tab("a")?.home == nil)
        try TabStore.save(TabsFile(spaces: ["general": loaded]), to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.components(separatedBy: "\"home\"").count == 2)
    }

    @Test func aBrokenFileLoadsEmptyAndSaysWhy() throws {
        let url = file()
        try Data("{ not json".utf8).write(to: url)
        let loaded = TabStore.load(from: url)
        #expect(loaded.file == TabsFile())
        #expect(loaded.problem?.contains("tabs.json") == true)
    }

    @Test func aDayGetsOneBackupAndTheOldestPastAWeekGo() throws {
        let url = file()
        let folder = url.deletingLastPathComponent().appending(path: "backups")
        let day = { (n: Int) in Date(timeIntervalSince1970: 1_796_000_000 + Double(n) * 86_400) }
        for n in 0..<9 {
            try Data("\(n)".utf8).write(to: url)
            #expect(try TabStore.backUp(url, into: folder, today: day(n)))
        }
        try Data("later".utf8).write(to: url)
        #expect(try !TabStore.backUp(url, into: folder, today: day(8)))
        let kept = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(kept.count == 7)
        let text = { (name: String) in try String(contentsOf: folder.appending(path: name), encoding: .utf8) }
        #expect(try text(kept[0]) == "2")
        #expect(try text(kept[6]) == "8")
    }

    private func shelfList() -> TabList {
        var tabs = TabList(pinned: [Tab(id: "p", url: "https://p.test/a", title: "P page"), Tab(id: "f", url: "https://f.test/", title: "F")],
                           open: [Tab(id: "o", url: "https://o.test/", title: "O"), Tab(id: "o2", url: "https://o2.test/"),
                                  Tab(id: "o3", url: "https://o3.test/")], active: "o")
        tabs.move("f", to: .favorite(0))
        _ = tabs.makeSplit(["o", "o2"])
        tabs.update("p", url: "https://p.test/deep", title: "Deep")
        _ = tabs.archive("o3", limit: 5)
        tabs.idle = ["o": 4]
        return tabs
    }

    @Test func sharedKeepsTheShelfAtHomeAndEmptiesTheWindowsOwnPart() {
        let shared = shelfList().shared
        #expect(shared.favorites.map(\.id) == ["f"])
        #expect(shared.pinned.map(\.id) == ["f", "p"])
        #expect(shared.tab("p")?.url == "https://p.test/a")
        #expect(shared.tab("p")?.title == "P page")
        #expect(shared.open.isEmpty && shared.archived.isEmpty && shared.splits.isEmpty && shared.idle.isEmpty)
        #expect(shared.active == nil)
        #expect(shelfList().splits.count == 1 && shelfList().archived.count == 1)
    }

    @Test func sameShelfIgnoresBrowsingAndSeesEdits() {
        let base = shelfList()
        var browsed = base
        browsed.update("p", url: "https://p.test/else", title: "Else")
        browsed.open(Tab(url: "https://new.test/"))
        browsed.active = "p"
        browsed.dissolve("o")
        #expect(base.sameShelf(as: browsed))
        var renamed = base
        renamed.rename("p", to: "Mine")
        #expect(!base.sameShelf(as: renamed))
        var moved = base
        moved.move("o2", to: .pinned(folder: nil, index: 0))
        #expect(!base.sameShelf(as: moved))
        var folded = base
        _ = folded.addFolder(name: "F", in: nil, at: 0)
        #expect(!base.sameShelf(as: folded))
        var rehomed = base
        _ = rehomed.setHome("p")
        #expect(!base.sameShelf(as: rehomed))
    }

    @Test func takingAShelfKeepsWhatWasOpenHereAndReportsWhatMoved() {
        var mine = shelfList()
        var theirs = TabList(pinned: [Tab(id: "p", url: "https://p.test/a", title: "P page"), Tab(id: "n", url: "https://n.test/", title: "N")])
        theirs.move("p", to: .pinned(folder: nil, index: 1))
        let change = mine.takeShelf(from: theirs.shared)
        #expect(change.left == ["f"])
        #expect(change.arrived == ["n"])
        #expect(mine.favorites.isEmpty)
        #expect(mine.pinned.map(\.id) == ["n", "p"])
        #expect(mine.tab("p")?.url == "https://p.test/deep")
        #expect(mine.tab("p")?.title == "Deep")
        #expect(mine.tab("n")?.url == "https://n.test/")
        #expect(mine.open.map(\.id) == ["o", "o2"])
        #expect(mine.splits == [["o", "o2"]])
    }

    @Test func takingAShelfDropsAnOpenTabNowPinnedAndRevalidatesSplits() {
        var mine = TabList(pinned: [Tab(id: "p", url: "https://p.test/")], open: [Tab(id: "a", url: "https://a.test/"), Tab(id: "b", url: "https://b.test/")])
        _ = mine.makeSplit(["a", "b"])
        let theirs = TabList(pinned: [Tab(id: "p", url: "https://p.test/"), Tab(id: "a", url: "https://a.test/")])
        _ = mine.takeShelf(from: theirs.shared)
        #expect(mine.open.map(\.id) == ["b"])
        #expect(mine.pinned.map(\.id) == ["p", "a"])
        #expect(mine.splits.isEmpty)
    }

    @Test func takingAShelfClearsTheShownTabOnlyWhenItLeft() {
        var mine = TabList(pinned: [Tab(id: "p", url: "https://p.test/"), Tab(id: "q", url: "https://q.test/")], active: "p")
        let keeps = TabList(pinned: [Tab(id: "p", url: "https://p.test/")])
        _ = mine.takeShelf(from: keeps.shared)
        #expect(mine.active == "p")
        _ = mine.takeShelf(from: TabList().shared)
        #expect(mine.active == nil)
    }
}
