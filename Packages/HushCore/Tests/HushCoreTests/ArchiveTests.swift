import Foundation
import Testing
import HushCore

private func list(pinned: [String] = [], open: [String] = [], splits: [[String]] = []) -> TabList {
    TabList(pinned: pinned.map { Tab(id: $0, url: "https://\($0).test/") },
            open: open.map { Tab(id: $0, url: "https://\($0).test/") }, splits: splits)
}

@Suite struct ArchiveTests {
    @Test func onlyOpenTabsAtOrPastTheTimeAreDue() {
        var tabs = list(pinned: ["p"], open: ["a", "b", "c", "d", "e"], splits: [["d", "e"]])
        tabs.active = "a"
        let idle: [String: TimeInterval] = ["p": 99, "a": 99, "b": 10, "c": 9.9, "d": 99, "e": 99]
        #expect(tabs.archiveDue(idle: idle, after: 10) == ["b"])
    }

    @Test func aTabWithNoClockIsNotDue() {
        let tabs = list(open: ["a", "b"])
        #expect(tabs.archiveDue(idle: ["a": 50], after: 10) == ["a"])
    }

    @Test func theNextArchiveIsTheSoonestTabThatCanGo() {
        var tabs = list(pinned: ["p"], open: ["a", "b", "c", "d", "e"], splits: [["d", "e"]])
        tabs.active = "a"
        #expect(tabs.nextArchive(idle: ["p": 99, "a": 99, "b": 4, "c": 7, "d": 99, "e": 99], after: 10) == 3)
        #expect(tabs.nextArchive(idle: ["b": 15, "c": 7], after: 10) == 0)
        #expect(tabs.nextArchive(idle: ["b": 4], after: 0) == nil)
        var alone = list(pinned: ["p"], open: ["a"])
        alone.active = "a"
        #expect(alone.nextArchive(idle: ["p": 99, "a": 99], after: 10) == nil)
    }

    @Test func archivingPutsTheNewestFirstAndKeepsTheLimit() {
        var tabs = list(open: ["a", "b", "c", "d"])
        tabs.active = "d"
        let moved = ["a", "b", "c"].map { tabs.archive($0, limit: 2) }
        #expect(moved == [true, true, true])
        #expect(tabs.archived.map(\.id) == ["c", "b"])
        #expect(tabs.open.map(\.id) == ["d"])
    }

    @Test func theActiveTabASplitMemberAndAPinnedTabDontArchive() {
        var tabs = list(pinned: ["p"], open: ["a", "b", "c"], splits: [["b", "c"]])
        tabs.active = "a"
        let moved = ["a", "b", "p"].map { tabs.archive($0, limit: 50) }
        #expect(moved == [false, false, false])
        #expect(tabs.archived.isEmpty)
        #expect(tabs.order.map(\.id) == ["p", "a", "b", "c"])
    }

    @Test func unarchivingOpensTheTabAfterTheOpenTabs() {
        var tabs = list(open: ["a", "b"])
        tabs.active = "b"
        tabs.archive("a", limit: 50)
        let back = tabs.unarchive("a")
        #expect(back?.id == "a")
        #expect(tabs.open.map(\.id) == ["b", "a"])
        #expect(tabs.archived.isEmpty)
        let again = tabs.unarchive("a")
        #expect(again == nil)
    }

    @Test func theArchiveItsTimeAndIdleTimesSurviveASaveAndAnOlderFileLoads() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "hushcore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "tabs.json")
        var tabs = list(open: ["a", "b"])
        tabs.active = "b"
        tabs.archive("a", limit: 50)
        tabs.idle = ["b": 12.5]
        var file = TabsFile(spaces: ["general": tabs])
        file.archiveAfter = 86400
        try TabStore.save(file, to: url)
        let saved = TabStore.load(from: url).file
        #expect(saved.archiveAfter == 86400)
        let loaded = try #require(saved.spaces["general"])
        #expect(loaded.archived.map(\.id) == ["a"])
        #expect(loaded.idle == ["b": 12.5])

        let json = #"{"version":1,"spaces":{"general":{"pinned":[],"open":[{"id":"a","url":"https://a.test/"}]}}}"#
        try Data(json.utf8).write(to: url)
        let olderFile = TabStore.load(from: url).file
        #expect(olderFile.archiveAfter == nil)
        let older = try #require(olderFile.spaces["general"])
        #expect(older.archived.isEmpty)
        #expect(older.idle.isEmpty)
    }
}
