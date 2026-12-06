import Foundation
import Testing
import HushCore

private func tab(_ id: String, _ parent: String, _ url: String, title: String = "", rename: String? = nil) -> [String: Any] {
    ["id": id, "parentID": parent, "childrenIds": [String](), "title": rename ?? NSNull(),
     "data": ["tab": ["savedURL": url, "savedTitle": title]]]
}

private func folder(_ id: String, _ parent: String, _ title: String, _ children: [String]) -> [String: Any] {
    ["id": id, "parentID": parent, "childrenIds": children, "title": title, "data": ["list": [String: Any]()]]
}

private func box(_ id: String, _ kind: String, _ children: [String], parent: String? = nil) -> [String: Any] {
    let data: [String: Any] = kind == "container" ? ["itemContainer": ["containerType": ["spaceItems": [String: Any]()]]] : [kind: [String: Any]()]
    return ["id": id, "parentID": parent ?? NSNull(), "childrenIds": children, "title": NSNull(), "data": data]
}

private func space(_ id: String, _ title: String, pinned: String, unpinned: String, profile: [String: Any] = ["default": true]) -> [String: Any] {
    ["id": id, "title": title, "containerIDs": ["pinned", pinned, "unpinned", unpinned], "profile": profile]
}

private var custom: [String: Any] { ["custom": ["_0": ["machineID": "m", "directoryBasename": "Profile 2"]]] }

// Arc writes each list as an id then its record, and the containers sit in sidebar.containers[1].
private func file(spaces: [[String: Any]], items: [[String: Any]], topApps: [Any] = []) -> Data {
    let root: [String: Any] = ["version": 1, "sidebar": ["containers": [["global": [String: Any]()],
        ["spaces": spaces.flatMap { [$0["id"]!, $0] }, "items": items.flatMap { [$0["id"]!, $0] }, "topAppsContainerIDs": topApps]]]]
    return try! JSONSerialization.data(withJSONObject: root)
}

private func outline(_ items: [PinnedItem], depth: Int = 0) -> [String] {
    items.flatMap { item -> [String] in
        let pad = String(repeating: ".", count: depth)
        switch item {
        case .tab(let tab): return [pad + tab.url + (tab.title.isEmpty ? "" : " " + tab.title) + (tab.name.map { " [\($0)]" } ?? "")]
        case .folder(let folder): return [pad + (folder.collapsed ? "+" : "-") + folder.name] + outline(folder.items, depth: depth + 1)
        }
    }
}

private func hush(_ names: [String]) -> [Space] { names.map { Space(id: $0.lowercased(), name: $0) } }

@Suite struct FromArcTests {
    @Test func pinnedTabsKeepArcsOrderFoldersAndRenames() throws {
        let data = file(spaces: [space("s1", "General", pinned: "p1", unpinned: "u1")], items: [
            box("p1", "container", ["a", "work", "mail"]), box("u1", "container", ["open"]),
            tab("a", "p1", "https://a.test/", title: "A"),
            folder("work", "p1", "Work", ["b", "deep"]),
            tab("b", "work", "https://b.test/", title: "B"),
            folder("deep", "work", "Deep", ["c"]),
            tab("c", "deep", "http://c.test/x", title: "C"),
            tab("mail", "p1", "https://mail.test/", title: "Inbox (3)", rename: "Mail"),
            tab("open", "u1", "https://open.test/"),
        ])
        let arc = try FromArc.Sidebar.parse(data)
        #expect(arc.spaces.map(\.name) == ["General"])
        #expect(outline(arc.spaces[0].items) == [
            "https://a.test/ A", "+Work", ".https://b.test/ B", ".+Deep", "..http://c.test/x C", "https://mail.test/ Inbox (3) [Mail]",
        ])
    }

    @Test func aSplitsTabsComeOverPlainAndNonWebItemsStayOut() throws {
        let data = file(spaces: [space("s1", "General", pinned: "p1", unpinned: "u1")], items: [
            box("p1", "container", ["split", "easel", "doc", "file", "arcurl", "z"]), box("u1", "container", []),
            box("split", "splitView", ["l", "r"], parent: "p1"),
            tab("l", "split", "https://left.test/"), tab("r", "split", "https://right.test/"),
            box("easel", "easel", [], parent: "p1"), box("doc", "arcDocument", [], parent: "p1"),
            tab("file", "p1", "file:///Users/someone/notes.txt"), tab("arcurl", "p1", "arc://extensions"),
            tab("z", "p1", "https://z.test/"),
        ])
        let arc = try FromArc.Sidebar.parse(data)
        #expect(outline(arc.spaces[0].items) == ["https://left.test/", "https://right.test/", "https://z.test/"])
        #expect(arc.staying == FromArc.Staying(notes: 1, easels: 1, otherTabs: 2))
        #expect(arc.plan(into: hush(["General"])).staying == arc.staying)
    }

    @Test func stayingNamesOnlyTheKindsArcKeeps() {
        #expect(FromArc.Staying(notes: 3, easels: 24, otherTabs: 2).line == "Staying in Arc: 3 notes, 24 easels and 2 tabs that aren't web pages")
        #expect(FromArc.Staying(notes: 1, easels: 0, otherTabs: 1).line == "Staying in Arc: 1 note and 1 tab that isn't a web page")
        #expect(FromArc.Staying(notes: 0, easels: 1, otherTabs: 0).line == "Staying in Arc: 1 easel")
        #expect(FromArc.Staying().line == nil)
    }

    @Test func favoritesGoByArcProfile() throws {
        let data = file(spaces: [space("s1", "General", pinned: "p1", unpinned: "u1"),
                                 space("s2", "Work", pinned: "p2", unpinned: "u2", profile: custom)], items: [
            box("p1", "container", []), box("u1", "container", []), box("p2", "container", []), box("u2", "container", []),
            box("t1", "container", ["f1", "f2"]), box("t2", "container", ["f3"]),
            tab("f1", "t1", "https://one.test/", title: "One"), tab("f2", "t1", "https://two.test/"),
            tab("f3", "t2", "https://three.test/"),
        ], topApps: [["default": true], "t1", custom, "t2"])
        let arc = try FromArc.Sidebar.parse(data)
        #expect(arc.spaces.map(\.profile) == ["Default", "Profile 2"])
        #expect(arc.favorites["Default"]?.map(\.url) == ["https://one.test/", "https://two.test/"])
        #expect(arc.favorites["Default"]?.first?.title == "One")
        #expect(arc.favorites["Profile 2"]?.map(\.url) == ["https://three.test/"])
    }

    @Test func aFileWithoutArcsContainersIsUnreadable() {
        #expect(throws: FromArc.Problem.unreadable) { try FromArc.Sidebar.parse(Data("{}".utf8)) }
        #expect(throws: FromArc.Problem.unreadable) { try FromArc.Sidebar.parse(Data("not json".utf8)) }
    }

    @Test func planMatchesSpacesByNameAndMakesTheRestNew() throws {
        let data = file(spaces: [space("s1", "general", pinned: "p1", unpinned: "u1"), space("s2", "Reading", pinned: "p2", unpinned: "u2"),
                                 space("s3", "Campus", pinned: "p3", unpinned: "u3"), space("s4", "Empty", pinned: "p4", unpinned: "u4")], items: [
            box("p1", "container", ["a"]), box("p2", "container", ["b", "c"]), box("p3", "container", ["d"]), box("p4", "container", []),
            box("u1", "container", []), box("u2", "container", []), box("u3", "container", []), box("u4", "container", []),
            box("t1", "container", ["f"]),
            tab("a", "p1", "https://a.test/"), tab("b", "p2", "https://b.test/"), tab("c", "p2", "https://c.test/"),
            tab("d", "p3", "https://d.test/"), tab("f", "t1", "https://f.test/"),
        ], topApps: [["default": true], "t1"])
        let plan = try FromArc.Sidebar.parse(data).plan(into: hush(["General", "Campus"]))
        #expect(plan.steps.map(\.arcName) == ["general", "Reading", "Campus"])
        #expect(plan.steps.map(\.target) == [.existing("general"), .new("Reading"), .existing("campus")])
        #expect(plan.steps.map(\.tabCount) == [2, 2, 1])
        #expect(plan.steps.map(\.profile) == ["Default", "Default", "Default"])
        #expect(plan.steps.map { $0.favorites.map(\.url) } == [["https://f.test/"], [], []])
        #expect(plan.leftOut == [])
    }

    @Test func historyGoesWithTheFirstStepOnEachArcProfile() throws {
        let data = file(spaces: [space("s0", "Empty", pinned: "p0", unpinned: "u0"), space("s1", "General", pinned: "p1", unpinned: "u1"),
                                 space("s2", "Campus", pinned: "p2", unpinned: "u2"), space("s3", "Work", pinned: "p3", unpinned: "u3", profile: custom)], items: [
            box("p0", "container", []), box("p1", "container", ["a"]), box("p2", "container", ["b"]), box("p3", "container", ["c"]),
            box("u0", "container", []), box("u1", "container", []), box("u2", "container", []), box("u3", "container", []),
            tab("a", "p1", "https://a.test/"), tab("b", "p2", "https://b.test/"), tab("c", "p3", "https://c.test/"),
        ])
        let plan = try FromArc.Sidebar.parse(data).plan(into: hush(["General", "Campus"]))
        #expect(plan.steps.map(\.arcName) == ["General", "Campus", "Work"])
        #expect(plan.steps.map(\.history) == [true, false, true])
    }

    // An Arc profile's sign-ins live in one Hush profile, so each new Space shares the profile of its Arc profile's first Space.
    @Test func newSpacesShareTheProfileOfTheirArcProfilesFirstSpace() throws {
        let data = file(spaces: [space("s1", "Reading", pinned: "p1", unpinned: "u1"), space("s2", "General", pinned: "p2", unpinned: "u2"),
                                 space("s3", "Work", pinned: "p3", unpinned: "u3", profile: custom),
                                 space("s4", "Play", pinned: "p4", unpinned: "u4", profile: custom)], items: [
            box("p1", "container", ["a"]), box("p2", "container", ["b"]), box("p3", "container", ["c"]), box("p4", "container", ["d"]),
            box("u1", "container", []), box("u2", "container", []), box("u3", "container", []), box("u4", "container", []),
            tab("a", "p1", "https://a.test/"), tab("b", "p2", "https://b.test/"), tab("c", "p3", "https://c.test/"), tab("d", "p4", "https://d.test/"),
        ])
        let plan = try FromArc.Sidebar.parse(data).plan(into: hush(["General", "Campus"]))
        #expect(plan.steps.map(\.target) == [.new("Reading"), .existing("general"), .new("Work"), .new("Play")])
        #expect(plan.steps.map(\.profileFrom) == [.existing("general"), nil, nil, .new("Work")])
    }

    @Test func newSpacesStopAtTheLimit() throws {
        let data = file(spaces: [space("s1", "Ten", pinned: "p1", unpinned: "u1"), space("s2", "Eleven", pinned: "p2", unpinned: "u2")], items: [
            box("p1", "container", ["a"]), box("p2", "container", ["b"]), box("u1", "container", []), box("u2", "container", []),
            tab("a", "p1", "https://a.test/"), tab("b", "p2", "https://b.test/"),
        ])
        let plan = try FromArc.Sidebar.parse(data).plan(into: hush(["General", "A", "B", "C", "D", "E", "F", "G"]))
        #expect(plan.steps.map(\.target) == [.new("Ten")])
        #expect(plan.leftOut == ["Eleven"])
    }
}

@Suite struct AdoptTests {
    private func pinned(_ urls: [String]) -> TabList { TabList(pinned: urls.map { Tab(id: $0, url: $0) }) }
    private func arcTab(_ url: String) -> PinnedItem { .tab(Tab(url: url)) }
    private func arcFolder(_ name: String, _ items: [PinnedItem]) -> PinnedItem { .folder(PinnedFolder(name: name, collapsed: true, items: items)) }

    @Test func arcsTabsGoAfterTheSpacesOwn() {
        var list = pinned(["https://own.test/"])
        let added = list.adopt([arcTab("https://a.test/"), arcFolder("Work", [arcTab("https://b.test/")])], favorites: [])
        #expect(added == 2)
        #expect(outline(list.shelf) == ["https://own.test/", "https://a.test/", "+Work", ".https://b.test/"])
        #expect(list.pinned.map(\.home) == ["https://own.test/", "https://a.test/", "https://b.test/"])
    }

    @Test func aPinnedAddressStaysOutSoASecondImportAddsNothing() {
        var list = pinned(["https://own.test"])
        let items = [arcTab("https://own.test/"), arcFolder("Work", [arcTab("https://b.test/"), arcTab("https://b.test/")])]
        #expect(list.adopt(items, favorites: []) == 1)
        let once = list
        #expect(list.adopt(items, favorites: []) == 0)
        #expect(list == once)
    }

    @Test func aFolderWithTheSameNameTakesTheNewTabs() {
        var list = pinned(["https://own.test/"])
        list.addFolder(id: "work", name: "Work", in: nil, at: 1)
        list.adopt([arcFolder("Work", [arcTab("https://b.test/"), arcFolder("Deep", [arcTab("https://c.test/")])])], favorites: [])
        #expect(list.folders.count == 2)
        #expect(outline(list.shelf) == ["https://own.test/", "-Work", ".https://b.test/", ".+Deep", "..https://c.test/"])
    }

    @Test func aNewFolderLeftEmptyStaysOut() {
        var list = pinned(["https://own.test/"])
        #expect(list.adopt([arcFolder("Old", [arcTab("https://own.test/"), arcFolder("Empty", [])])], favorites: []) == 0)
        #expect(outline(list.shelf) == ["https://own.test/"])
    }

    @Test func favoritesJoinTheTilesUnlessTheSpacePinsTheAddress() {
        var list = pinned(["https://own.test/"])
        let added = list.adopt([arcTab("https://a.test/")], favorites: [Tab(url: "https://own.test/"), Tab(url: "https://fav.test/"), Tab(url: "https://a.test/")])
        #expect(added == 2)
        #expect(list.favorites.map(\.url) == ["https://fav.test/"])
        #expect(outline(list.shelf) == ["https://own.test/", "https://a.test/"])
    }
}
