import Foundation
import Testing
import HushCore

@Suite struct StoreMoveTests {
    private let home = URL(fileURLWithPath: "/Users/someone/Library", isDirectory: true)
    private let profiles = URL(fileURLWithPath: "/box/Engine/User Data", isDirectory: true)
    private let bundle = "dev.hla.hush.webkit"

    private func plan(_ list: ProfileList, keep: Set<String> = [], on disk: Set<String>, apart: Set<String> = []) -> [StoreMove.Step] {
        StoreMove.plan(entries: list.entries, profiles: profiles, bundleID: bundle, library: home, keep: keep,
                       exists: { disk.contains($0.path) }, sameVolume: { from, _ in !apart.contains(from.path) })
    }
    private func store(_ id: String) -> String { "/Users/someone/Library/WebKit/dev.hla.hush.webkit/WebsiteDataStore/\(id.lowercased())" }
    private func data(_ id: String) -> String { "/Users/someone/Library/WebKit/dev.hla.hush.webkit/WebExtensions/\(id.uppercased())" }
    private func url(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }
    private func places(_ entry: ProfileList.Entry, kept: Set<String> = [], skip: StoreMove.Skip?, on disk: Set<String>) -> [StoreMove.Place] {
        let found = StoreMove.places(of: entry, in: profiles.appending(path: entry.folder), kept: kept, skip: skip, library: home, bundleID: bundle) {
            disk.contains($0.path)
        }
        return [found.store, found.data]
    }
    private func newStore(_ entry: ProfileList.Entry) -> String { "/box/Engine/User Data/\(entry.folder)/WebKit" }
    private func newData(_ entry: ProfileList.Entry) -> String { "/box/Engine/User Data/\(entry.folder)/WebExtensions" }
    private let stores = "/Users/someone/Library/WebKit/dev.hla.hush.webkit/WebsiteDataStore"
    private let extensions = "/Users/someone/Library/WebKit/dev.hla.hush.webkit/WebExtensions"
    private func census(_ folders: [String: [String]?], named: Set<UUID> = [], bundleID: String = "dev.hla.hush.webkit") -> StoreMove.Leftovers? {
        StoreMove.leftovers(library: home, bundleID: bundleID, named: named) { folder in folders[folder.path] ?? [] }
    }

    @Test func aProfilesStoreAndExtensionDataMoveIntoItsFolder() {
        var list = ProfileList()
        let entry = list.add(name: "General")
        let steps = plan(list, on: [store(entry.folder), data(entry.folder)])
        #expect(steps == [.move(from: url(store(entry.folder)), to: url("/box/Engine/User Data/\(entry.folder)/WebKit")),
                          .move(from: url(data(entry.folder)), to: url("/box/Engine/User Data/\(entry.folder)/WebExtensions"))])
    }

    // A folder from a spaces file, like Default, keeps its own name while WebKit named the store by the id beside it.
    @Test func aNamedFolderMovesTheStoreItsIDNames() throws {
        var list = ProfileList()
        let entry = list.add(name: "Campus", folder: "Default")
        let id = try #require(entry.store)
        #expect(plan(list, on: [store(id)]) == [.move(from: url(store(id)), to: url("/box/Engine/User Data/Default/WebKit"))])
    }

    // A profile made after the box keeps everything in its folder already, so a launch finds nothing to move.
    @Test func nothingOutsideTheFolderMovesNothing() {
        var list = ProfileList()
        let entry = list.add(name: "General")
        #expect(plan(list, on: ["/box/Engine/User Data/\(entry.folder)/WebKit"]).isEmpty)
    }

    // A store in both places means something wrote the new one first, so neither is touched and the launch says so.
    @Test func aStoreInBothPlacesStaysWhereItIs() {
        var list = ProfileList()
        let entry = list.add(name: "General")
        let new = "/box/Engine/User Data/\(entry.folder)/WebKit"
        #expect(plan(list, on: [store(entry.folder), new]) == [.clash(old: url(store(entry.folder)), new: url(new))])
    }

    // A test names a profile with --hush-real-store to keep it the way the build before the box made it, so the move leaves it.
    @Test func aKeptProfileStaysOutside() {
        var list = ProfileList()
        let entry = list.add(name: "Stored")
        #expect(plan(list, keep: ["Stored"], on: [store(entry.folder), data(entry.folder)]).isEmpty)
    }

    // A move across volumes copies and can stop halfway, so one such move turns the whole plan into nothing but the reasons.
    @Test func aMoveAcrossVolumesMovesNothing() {
        var list = ProfileList()
        let near = list.add(name: "General")
        let far = list.add(name: "Campus")
        let steps = plan(list, on: [store(near.folder), store(far.folder), data(far.folder)], apart: [store(far.folder)])
        #expect(steps == [.otherVolume(old: url(store(far.folder)), new: url("/box/Engine/User Data/\(far.folder)/WebKit"))])
    }

    @Test func aDeletedProfilesOldPlacesAreTheOnesItsIDNames() throws {
        var list = ProfileList()
        list.remove(list.add(name: "Gone", folder: "Default").folder)
        let id = try #require(list.waiting.first?.store)
        let places = try #require(StoreMove.oldPlaces(of: list.waiting[0], library: home, bundleID: bundle))
        #expect([places.store, places.data] == [url(store(id)), url(data(id))])
    }

    // A bundle id that is more than one folder name would point the move somewhere else, so it plans nothing.
    @Test func aBundleIDThatIsNoFolderNamePlansNothing() {
        var list = ProfileList()
        _ = list.add(name: "General")
        let steps = StoreMove.plan(entries: list.entries, profiles: profiles, bundleID: "../Safari", library: home, keep: [],
                                   exists: { _ in true }, sameVolume: { _, _ in true })
        #expect(steps.isEmpty)
        #expect(census([:], bundleID: "../Safari") == nil)
    }

    // Every old folder counts, the book's or not, so a store the book never named keeps the move from reading as done.
    @Test func theCensusCountsEveryOldFolderLeft() {
        #expect(census([stores: ["ce38da32-6645-4b29-a4be-1687b8697098", "anything", ".DS_Store"], extensions: ["CE38DA32-6645-4B29-A4BE-1687B8697098"]])
                == .init(named: 0, unnamed: 3))
        #expect(census([:]) == .init(named: 0, unnamed: 0))
    }

    // A profile deleted before the box can leave folders the book no longer names, so the count says which of them the book knows.
    @Test func theCensusSplitsWhatTheBookNamesFromWhatItNeverNamed() throws {
        let kept = try #require(UUID(uuidString: "CE38DA32-6645-4B29-A4BE-1687B8697098"))
        let waiting = try #require(UUID(uuidString: "0B1C4E2A-9D7F-4C11-8E55-2F6A3B9C1D70"))
        let folders: [String: [String]?] = [
            stores: ["ce38da32-6645-4b29-a4be-1687b8697098", "0b1c4e2a-9d7f-4c11-8e55-2f6a3b9c1d70", "5e0a1f3c-7b2d-4e9a-a6c8-1d3f5b7e9a20", "anything", ".DS_Store"],
            extensions: ["CE38DA32-6645-4B29-A4BE-1687B8697098", "77D1A0B4-3C5E-4F6A-8B9C-0D1E2F3A4B5C"],
        ]
        #expect(census(folders, named: [kept, waiting]) == .init(named: 3, unnamed: 3))
    }

    // A folder the launch can't read may still hold stores, so the count is unknown and the move never reads as done.
    @Test func anUnreadableOldFolderLeavesTheCountUnknown() {
        #expect(census([stores: [], extensions: nil]) == nil)
        #expect(census([stores: nil]) == nil)
    }

    @Test func aLaunchMovesOnlyInTheBoxWithABookAndOnlyOnce() {
        let move = { (done: Bool, testing: Bool, debug: Bool, own: Bool, guarded: Bool, readable: Bool, locked: Bool) in
            StoreMove.skip(done: done, testing: testing, debugBuild: debug, ownHome: own, locked: locked, guarded: guarded, bookReadable: readable)
        }
        #expect(move(false, false, false, false, true, true, true) == nil)
        #expect(move(true, false, false, false, true, true, true) == .done)
        #expect(move(false, false, false, false, false, true, true) == .unguarded)
        #expect(move(false, false, false, false, true, false, true) == .unreadableBook)
        #expect(move(false, false, false, false, true, true, false) == .unlocked)
        #expect(move(false, false, false, false, false, false, false) == .unlocked)
        #expect(move(true, false, false, false, true, true, false) == .done)
        #expect(move(false, true, false, true, true, true, true) == .releaseTest)
        #expect(move(false, true, true, false, true, true, true) == .sharedHome)
        #expect(move(false, true, true, true, false, true, true) == .unguarded)
        #expect(move(false, true, true, true, true, true, true) == nil)
    }

    // A move that failed or never ran leaves data in its old place, so the profile opens it there and makes no new place beside it.
    @Test func aProfileOpensEachPlaceWhereItsDataSitsUntilTheMarkerLands() {
        var list = ProfileList()
        let entry = list.add(name: "Campus")
        let fresh = list.add(name: "New")
        for skip: StoreMove.Skip? in [nil, .unguarded, .unlocked, .unreadableBook] {
            #expect(places(entry, skip: skip, on: [store(entry.folder), data(entry.folder)]) == [.old, .old])
            #expect(places(entry, skip: skip, on: [newStore(entry), data(entry.folder)]) == [.folder, .old])
            #expect(places(entry, skip: skip, on: [store(entry.folder), newData(entry)]) == [.old, .folder])
            #expect(places(entry, skip: skip, on: [store(entry.folder), newStore(entry), data(entry.folder), newData(entry)]) == [.folder, .folder])
            #expect(places(entry, skip: skip, on: [newStore(entry), newData(entry)]) == [.folder, .folder])
            #expect(places(fresh, skip: skip, on: [store(entry.folder), data(entry.folder)]) == [.folder, .folder])
        }
    }

    // Once the marker lands nothing is left to find, and a test that can't own WebKit's folders never opens one there.
    @Test func aDoneOrTestSkipOpensTheFolderWhateverIsOutside() {
        var list = ProfileList()
        let entry = list.add(name: "Campus")
        for skip: StoreMove.Skip in [.done, .releaseTest, .sharedHome] {
            #expect(places(entry, skip: skip, on: [store(entry.folder), data(entry.folder)]) == [.folder, .folder])
        }
    }

    @Test func aKeptProfileOpensItsOldPlacesBeforeTheyExist() {
        var list = ProfileList()
        let entry = list.add(name: "Campus")
        #expect(places(entry, kept: ["Campus"], skip: nil, on: []) == [.old, .old])
        #expect(places(entry, kept: ["Campus"], skip: .unguarded, on: [newStore(entry)]) == [.old, .old])
    }
}
