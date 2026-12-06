import Foundation
import Testing
import HushCore

private func tab(_ id: String) -> Tab { Tab(id: id, url: "https://\(id).test/") }

private func list(pinned: [String] = [], open: [String] = []) -> TabList {
    TabList(pinned: pinned.map(tab), open: open.map(tab))
}

// p, then Work holding w1 and Docs (d1), then q.
private func nested() -> TabList {
    var tabs = list(pinned: ["p", "w1", "d1", "q"])
    let work = tabs.addFolder(id: "work", name: "Work", in: nil, at: 1)
    tabs.addFolder(id: "docs", name: "Docs", in: work, at: 0)
    let ok1 = tabs.move("w1", to: .pinned(folder: "work", index: 0))
    #expect(ok1)
    let ok2 = tabs.move("d1", to: .pinned(folder: "docs", index: 0))
    #expect(ok2)
    return tabs
}

private func lines(_ tabs: TabList) -> [String] {
    tabs.shelfLines().map { line in
        let mark = switch line.kind {
        case .tab: ""
        case .folder(_, let collapsed): collapsed ? "+" : "-"
        }
        return String(repeating: ".", count: line.depth) + mark + line.id
    }
}

@Suite struct FolderTests {
    @Test func aFileWithoutFoldersLoadsAsTopLevelTabsAndSavesWithoutAFoldersKey() throws {
        let old = #"{"pinned":[{"id":"p","url":"https://p.test/"},{"id":"q","url":"https://q.test/"}],"open":[]}"#
        let tabs = try JSONDecoder().decode(TabList.self, from: Data(old.utf8))
        #expect(lines(tabs) == ["p", "q"])
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(tabs)) as? [String: Any]
        #expect(saved?["folders"] == nil)
    }

    // An older Hush reads only the flat list, so every pinned tab survives a downgrade.
    @Test func foldersRoundTripWhileThePinnedListStaysFlat() throws {
        var tabs = nested()
        let ok3 = tabs.setCollapsed("docs", true)
        #expect(ok3)
        let data = try JSONEncoder().encode(tabs)
        let back = try JSONDecoder().decode(TabList.self, from: data)
        #expect(back == tabs)
        #expect(back.pinned.map(\.id) == ["p", "w1", "d1", "q"])
        #expect(lines(back) == ["p", "-work", ".w1", ".+docs", "q"])
        let flat = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect((flat?["pinned"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == ["p", "w1", "d1", "q"])
    }

    @Test func aFolderLayoutThatNamesUnknownOrMissingTabsStillLoadsEveryTab() throws {
        let file = #"{"pinned":[{"id":"p","url":"https://p.test/"},{"id":"q","url":"https://q.test/"}],"#
            + #""folders":[{"id":"f","name":"F","collapsed":false,"items":["q","gone"]}],"open":[]}"#
        let tabs = try JSONDecoder().decode(TabList.self, from: Data(file.utf8))
        #expect(lines(tabs) == ["-f", ".q", "p"])
    }

    @Test func aTabMovesIntoASubfolderAndOutAndAnOpenTabPinsOnTheWayIn() {
        var tabs = nested()
        let ok4 = tabs.move("p", to: .pinned(folder: "docs", index: 1))
        #expect(ok4)
        #expect(lines(tabs) == ["-work", ".w1", ".-docs", "..d1", "..p", "q"])
        let ok5 = tabs.move("p", to: .pinned(folder: nil, index: 0))
        #expect(ok5)
        #expect(lines(tabs) == ["p", "-work", ".w1", ".-docs", "..d1", "q"])
        tabs.open(tab("o"))
        let ok6 = tabs.move("o", to: .pinned(folder: "work", index: 0))
        #expect(ok6)
        #expect(tabs.isPinned("o"))
        #expect(tabs.tab("o")?.home == "https://o.test/")
        let ok7 = tabs.move("d1", to: .open(0))
        #expect(ok7)
        #expect(tabs.open.map(\.id) == ["d1"])
        #expect(tabs.tab("d1")?.home == nil)
    }

    @Test func aFolderNeverMovesIntoItselfItsSubfolderOrTheOpenTabs() {
        var tabs = nested()
        let ok8 = tabs.move("work", to: .pinned(folder: "work", index: 0))
        #expect(!ok8)
        let ok9 = tabs.move("work", to: .pinned(folder: "docs", index: 0))
        #expect(!ok9)
        let ok10 = tabs.move("work", to: .open(0))
        #expect(!ok10)
        let ok11 = tabs.move("docs", to: .pinned(folder: nil, index: 0))
        #expect(ok11)
        #expect(lines(tabs) == ["-docs", ".d1", "p", "-work", ".w1", "q"])
    }

    @Test func separatingAFolderLiftsItsItemsIntoItsPlaceAndGatheringPutsItBack() {
        var tabs = nested()
        let was = tabs.separateFolder("work")
        #expect(was?.parent == nil)
        #expect(was?.index == 1)
        #expect(was?.folder.items.map(\.id) == ["w1", "docs"])
        #expect(lines(tabs) == ["p", "w1", "-docs", ".d1", "q"])
        #expect(tabs.folders.map(\.id) == ["docs"])
        #expect(tabs.separateFolder("work") == nil)
        guard let was else { return }
        let ok12 = tabs.gather(was)
        #expect(ok12)
        #expect(lines(tabs) == ["p", "-work", ".w1", ".-docs", "..d1", "q"])
        #expect(tabs.folder("work")?.name == "Work")
        let ok13 = tabs.gather(was)
        #expect(!ok13)
    }

    @Test func gatheringTakesOnlyTheItemsStillPinnedAndKeepsWhatASubfolderHoldsNow() {
        var tabs = nested()
        guard let was = tabs.separateFolder("work") else { return }
        tabs.move("w1", to: .open(0))
        tabs.move("q", to: .pinned(folder: "docs", index: 1))
        let ok19 = tabs.gather(was)
        #expect(ok19)
        #expect(lines(tabs) == ["p", "-work", ".-docs", "..d1", "..q"])
        #expect(tabs.open.map(\.id) == ["w1"])
    }

    @Test func aGatheredFolderWhoseParentIsGoneLandsLast() {
        var tabs = nested()
        guard let was = tabs.separateFolder("docs") else { return }
        #expect(was.parent == "work")
        #expect(was.index == 1)
        tabs.separateFolder("work")
        #expect(lines(tabs) == ["p", "w1", "d1", "q"])
        let ok20 = tabs.gather(was)
        #expect(ok20)
        #expect(lines(tabs) == ["p", "w1", "q", "-docs", ".d1"])
    }

    @Test func aDeletedFolderComesBackWholeAtItsPlaceWithoutWhatTheListAlreadyHolds() {
        var tabs = nested()
        #expect(tabs.folderPlace(of: "p") == nil)
        guard let was = tabs.folderPlace(of: "work") else {
            Issue.record("work has no place")
            return
        }
        #expect(was.parent == nil)
        #expect(was.index == 1)
        #expect(was.folder.tabs.map(\.id) == ["w1", "d1"])
        for id in ["d1", "w1"] { tabs.remove(id) }
        tabs.takeFolder("work")
        #expect(lines(tabs) == ["p", "q"])
        // The user brought d1 back before Undo, and it landed last since its folder was gone.
        tabs.restore(tab("d1"), to: .pinned(folder: "docs", index: 0))
        #expect(tabs.restoreFolder(was) == ["w1"])
        #expect(lines(tabs) == ["p", "-work", ".w1", ".-docs", "q", "d1"])
        #expect(tabs.restoreFolder(was) == nil)
        #expect(lines(tabs) == ["p", "-work", ".w1", ".-docs", "q", "d1"])
    }

    @Test func aDeletedSubfolderWhoseParentIsGoneComesBackLast() {
        var tabs = nested()
        guard let was = tabs.folderPlace(of: "docs") else { return }
        tabs.remove("d1")
        tabs.takeFolder("docs")
        tabs.separateFolder("work")
        #expect(tabs.restoreFolder(was) == ["d1"])
        #expect(lines(tabs) == ["p", "w1", "q", "-docs", ".d1"])
        #expect(tabs.tab("d1")?.home == "https://d1.test/")
    }

    @Test func aTakenFolderLeavesWholeAndLandsLastInAnotherList() {
        var tabs = nested()
        let ok16 = tabs.move("q", to: .pinned(folder: "work", index: 1))
        #expect(ok16)
        tabs.join("q", beside: "w1", after: true)
        tabs.setCollapsed("docs", true)
        tabs.active = "d1"
        #expect(tabs.takeFolder("p") == nil)
        let taken = tabs.takeFolder("work")
        #expect(taken?.tabs.map(\.id) == ["w1", "q", "d1"])
        #expect(lines(tabs) == ["p"])
        #expect(tabs.pinned.map(\.id) == ["p"])
        #expect(tabs.folders.isEmpty)
        #expect(tabs.splits.isEmpty)
        #expect(tabs.active == nil)
        #expect(tabs.takeFolder("work") == nil)

        var other = list(pinned: ["x"], open: ["y"])
        other.addFolder(id: "old", name: "Old", in: nil, at: 0)
        if let taken { other.placeFolder(taken) }
        #expect(lines(other) == ["-old", "x", "-work", ".w1", ".q", ".+docs"])
        #expect(other.folder("work")?.name == "Work")
        #expect(other.pinned.map(\.id) == ["x", "w1", "q", "d1"])
        #expect(other.open.map(\.id) == ["y"])
    }

    // Arc keeps the shown tab in view under a closed folder, so the user still sees where they are.
    @Test func aClosedFolderHidesItsTabsButTheShownOne() {
        var tabs = nested()
        let ok14 = tabs.setCollapsed("work", true)
        #expect(ok14)
        #expect(lines(tabs) == ["p", "+work", "q"])
        tabs.active = "d1"
        #expect(lines(tabs) == ["p", "+work", ".d1", "q"])
        let shown = tabs.shelfLines()[2]
        #expect(shown.folder == "docs")
        #expect(shown.index == 0)
    }

    @Test func aRemovedTabGoesBackToThePlaceItHad() {
        var tabs = nested()
        tabs.open(tab("a"))
        tabs.open(tab("f"))
        let ok17 = tabs.move("f", to: .favorite(0))
        #expect(ok17)
        #expect(tabs.place(of: "f") == .favorite(0))
        #expect(tabs.place(of: "p") == .pinned(folder: nil, index: 0))
        #expect(tabs.place(of: "w1") == .pinned(folder: "work", index: 0))
        #expect(tabs.place(of: "d1") == .pinned(folder: "docs", index: 0))
        #expect(tabs.place(of: "q") == .pinned(folder: nil, index: 2))
        #expect(tabs.place(of: "a") == .open(0))
        #expect(tabs.place(of: "work") == nil)
        #expect(tabs.place(of: "gone") == nil)

        let before = lines(tabs)
        for id in ["w1", "d1", "q", "f", "a"] {
            let place = tabs.place(of: id)
            let removed = tabs.remove(id)
            #expect(tabs.place(of: id) == nil)
            if let place, let removed { tabs.restore(removed.tab, to: place) }
            #expect(tabs.place(of: id) == place)
        }
        #expect(lines(tabs) == before)
        #expect(tabs.favorites.map(\.id) == ["f"])
        #expect(tabs.open.map(\.id) == ["a"])
    }

    @Test func aRemovedTabWhoseFolderIsGoneLandsLastAmongThePinnedWithItsPinnedURL() {
        var tabs = nested()
        tabs.update("d1", url: "https://away.test/", title: "Away")
        let removed = tabs.remove("d1")
        let ok18 = tabs.separateFolder("docs")
        #expect(ok18 != nil)
        if let removed { tabs.restore(removed.tab, to: .pinned(folder: "docs", index: 0)) }
        #expect(lines(tabs) == ["p", "-work", ".w1", "q", "d1"])
        #expect(tabs.tab("d1")?.home == "https://d1.test/")
        #expect(tabs.tab("d1")?.url == "https://away.test/")
    }

    @Test func aSplitMovesIntoAFolderWhole() {
        var tabs = list(pinned: ["p"], open: ["a", "b"])
        tabs.join("b", beside: "a", after: true)
        let folder = tabs.addFolder(id: "f", name: "F", in: nil, at: 1)
        let ok15 = tabs.moveToFolder("a", folder)
        #expect(ok15)
        #expect(lines(tabs) == ["p", "-f", ".a", ".b"])
        #expect(tabs.split(of: "a") == ["a", "b"])
        tabs.separate("b")
        tabs.join("p", beside: "a", after: true)
        #expect(lines(tabs) == ["-f", ".a", ".p", ".b"])
    }

    @Test func everyFoldersTabCountIncludesItsSubfolders() {
        var tabs = nested()
        tabs.addFolder(id: "empty", name: "Empty", in: "docs", at: 1)
        #expect(tabs.folderTabCounts == ["work": 2, "docs": 1, "empty": 0])
        #expect(list(pinned: ["p"]).folderTabCounts == [:])
    }

    @Test func aFolderTakesAColorAndAnIconAndGivesEachBack() {
        var tabs = nested()
        #expect(tabs.folder("work")?.color == nil)
        #expect(tabs.folder("work")?.icon == nil)
        let ok30 = tabs.setFolderColor("work", "#E0609E")
        #expect(ok30)
        let ok31 = tabs.setFolderColor("work", "#E0609E")
        #expect(!ok31)
        let ok32 = tabs.setFolderColor("gone", "#E0609E")
        #expect(!ok32)
        let ok33 = tabs.setFolderIcon("docs", " Book ")
        #expect(ok33)
        #expect(tabs.folder("docs")?.icon == "book")
        let ok34 = tabs.setFolderIcon("docs", "hello")
        #expect(ok34)
        #expect(tabs.folder("docs")?.icon == "h")
        #expect(tabs.folder("work")?.color == "#E0609E")
        #expect(tabs.folder("work")?.icon == nil)
        #expect(lines(tabs) == ["p", "-work", ".w1", ".-docs", "..d1", "q"])
        let ok35 = tabs.setFolderColor("work", nil)
        #expect(ok35)
        let ok36 = tabs.setFolderIcon("docs", "  ")
        #expect(ok36)
        #expect(tabs.folder("work")?.color == nil)
        #expect(tabs.folder("docs")?.icon == nil)
        let ok37 = tabs.setFolderIcon("docs", nil)
        #expect(!ok37)
    }

    @Test func aFoldersColorAndIconRoundTripAndAPlainFolderSavesNeitherKey() throws {
        var tabs = nested()
        tabs.setFolderColor("work", "#34A8B5")
        tabs.setFolderIcon("work", "📚")
        let data = try JSONEncoder().encode(tabs)
        let back = try JSONDecoder().decode(TabList.self, from: data)
        #expect(back == tabs)
        #expect(back.folder("work")?.color == "#34A8B5")
        #expect(back.folder("work")?.icon == "📚")
        let saved = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let work = (saved?["folders"] as? [Any])?.compactMap { $0 as? [String: Any] }.first
        #expect(work?["color"] as? String == "#34A8B5")
        #expect(work?["icon"] as? String == "📚")
        let docs = (work?["items"] as? [Any])?.compactMap { $0 as? [String: Any] }.first
        #expect(docs?["name"] as? String == "Docs")
        #expect(docs?["color"] == nil)
        #expect(docs?["icon"] == nil)
    }

    @Test func aColorOrIconHushCannotReadCostsOnlyThatField() throws {
        let file = #"{"pinned":[{"id":"p","url":"https://p.test/"},{"id":"q","url":"https://q.test/"}],"#
            + #""folders":["p",{"id":"f","name":"F","collapsed":true,"color":7,"icon":["x"],"items":["q"]}],"open":[]}"#
        let tabs = try JSONDecoder().decode(TabList.self, from: Data(file.utf8))
        #expect(lines(tabs) == ["p", "+f"])
        #expect(tabs.folder("f")?.color == nil)
        #expect(tabs.folder("f")?.icon == nil)
        #expect(tabs.folder("f")?.tabs.map(\.id) == ["q"])
    }

    @Test func aFoldersColorAndIconStayThroughASeparateADeleteAndACopy() {
        var tabs = nested()
        tabs.setFolderColor("work", "#D9383D")
        tabs.setFolderIcon("work", "flag")
        tabs.setFolderColor("docs", "#40B380")
        guard let split = tabs.separateFolder("work") else {
            Issue.record("work did not separate")
            return
        }
        tabs.gather(split)
        #expect(tabs.folder("work")?.color == "#D9383D")
        #expect(tabs.folder("work")?.icon == "flag")
        #expect(tabs.folder("docs")?.color == "#40B380")
        guard let was = tabs.folderPlace(of: "work") else { return }
        for id in ["d1", "w1"] { tabs.remove(id) }
        tabs.takeFolder("work")
        #expect(tabs.restoreFolder(was) == ["w1", "d1"])
        #expect(tabs.folder("work")?.color == "#D9383D")
        #expect(tabs.folder("work")?.icon == "flag")
        #expect(tabs.folder("docs")?.color == "#40B380")
        let copy = tabs.pinnedCopy()
        #expect(copy.folders.map(\.name) == ["Work", "Docs"])
        #expect(copy.folders.map(\.color) == ["#D9383D", "#40B380"])
        #expect(copy.folders.map(\.icon) == ["flag", nil])
        #expect(Set(copy.folders.map(\.id)).isDisjoint(with: ["work", "docs"]))
    }

    @Test func aFolderFromPickedTabsSitsWhereTheFirstWasAndHoldsThemInOrder() {
        var tabs = list(pinned: ["p", "a", "q", "b"], open: ["o1", "o2"])
        let made = tabs.folderFromTabs(["a", "b", "o2"], name: "New Folder", id: "f")
        #expect(made == "f")
        #expect(lines(tabs) == ["p", "-f", ".a", ".b", ".o2", "q"])
        #expect(tabs.open.map(\.id) == ["o1"])
    }

    @Test func pickedOpenTabsMakeAFolderAtTheEndOfThePinnedTabs() {
        var tabs = list(pinned: ["p"], open: ["o1", "o2", "o3"])
        tabs.folderFromTabs(["o1", "o3"], name: "New Folder", id: "f")
        #expect(lines(tabs) == ["p", "-f", ".o1", ".o3"])
        #expect(tabs.open.map(\.id) == ["o2"])
    }

    @Test func aFolderFromTabsInsideAFolderSitsInThatFolder() {
        var tabs = nested()
        tabs.folderFromTabs(["w1", "q"], name: "New Folder", id: "f")
        #expect(lines(tabs) == ["p", "-work", ".-f", "..w1", "..q", ".-docs", "..d1"])
    }

    @Test func favoritesAndMissingIdsAreLeftOutAndNothingMakesNoFolder() {
        var tabs = list(pinned: ["p", "a"])
        _ = tabs.move("p", to: .favorite(0))
        #expect(tabs.folderFromTabs(["p"], name: "New Folder", id: "f") == nil)
        #expect(tabs.folderFromTabs([], name: "New Folder", id: "f") == nil)
        #expect(tabs.folders.isEmpty)
        #expect(tabs.folderFromTabs(["p", "a", "zz"], name: "New Folder", id: "f") == "f")
        #expect(tabs.folder("f")?.tabs.map(\.id) == ["a"])
    }
}
