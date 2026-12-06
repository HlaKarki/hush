import Foundation
import Testing
import HushCore

@Suite struct ProfileListTests {
    private let id = UUID(uuidString: "CAC24223-4C07-4EE5-90D2-5DBB8DC54117")!

    @Test func aProfileTheListMakesTakesItsFolderAsItsStore() {
        var list = ProfileList()
        let made = list.add(name: "Six", id: id)
        #expect(made.folder == id.uuidString)
        #expect(made.store == nil)
        #expect(made.storeID == id)
        #expect(list.entries == [made])
        #expect(list.waiting.isEmpty)
    }

    @Test func aNamedFolderKeepsItsNameAndGetsAStoreOfItsOwn() {
        var list = ProfileList()
        let made = list.add(name: "General", folder: "Default", id: id)
        #expect(made.folder == "Default")
        #expect(made.storeID == id)
    }

    @Test func aDeletedProfileWaitsUntilItsFilesAreGone() {
        var list = ProfileList()
        let kept = list.add(name: "General", folder: "Default")
        let made = list.add(name: "Six", id: id)
        list.remove(made.folder)
        #expect(list.entries == [kept])
        #expect(list.waiting.map(\.storeID) == [id])
        #expect(list.clearsFolder(list.waiting[0]))
        list.cleared(list.waiting[0])
        #expect(list.waiting.isEmpty)
        #expect(list.entries == [kept])
    }

    @Test func aFolderTheListNeverMadeWaitsTooAndNamesNoStore() {
        var list = ProfileList()
        list.remove("Default")
        #expect(list.entries.isEmpty)
        #expect(list.waiting.map(\.folder) == ["Default"])
        #expect(list.waiting[0].storeID == nil)
    }

    @Test func aSecondDeleteOfAFolderThatWaitsAddsNothing() {
        var list = ProfileList()
        let made = list.add(name: "Six", id: id)
        list.remove(made.folder)
        list.remove(made.folder)
        #expect(list.waiting.count == 1)
    }

    // A re-added Default would open the deleted profile's store, so it gets a fresh folder and the old one still goes whole.
    @Test func aFolderThatWaitsIsNeverTakenAgain() {
        var list = ProfileList()
        list.remove(list.add(name: "Old", folder: "Default", id: id).folder)
        let fresh = UUID()
        let again = list.add(name: "New", folder: "Default", id: fresh)
        #expect(again.folder == fresh.uuidString)
        #expect(again.store == nil)
        #expect(list.clearsFolder(list.waiting[0]))
        list.cleared(list.waiting[0])
        #expect(list.add(name: "Later", folder: "Default").folder == "Default")
    }

    // A book from before that rule can hold a folder made again, so the deleted entry leaves the new profile's files alone.
    @Test func anOlderBooksFolderMadeAgainKeepsItsFiles() throws {
        let other = UUID()
        let text = #"[{"name":"Old","folder":"Default","store":"\#(id.uuidString)","removing":true},{"name":"New","folder":"Default","store":"\#(other.uuidString)"}]"#
        let older = try ProfileList(data: Data(text.utf8))
        #expect(!older.clearsFolder(older.waiting[0]))
    }

    @Test func theFileKeepsWhatWaitsAndAnOlderFileHasNothingWaiting() throws {
        var list = ProfileList()
        _ = list.add(name: "General", folder: "Default")
        list.remove(list.add(name: "Six", id: id).folder)
        #expect(try ProfileList(data: list.data) == list)

        let older = try ProfileList(data: Data(#"[{"name":"General","folder":"\#(id.uuidString)"},{"name":"Campus","folder":"Default","store":"\#(id.uuidString)"}]"#.utf8))
        #expect(older.entries.map(\.name) == ["General", "Campus"])
        #expect(older.entries.map(\.storeID) == [id, id])
        #expect(older.waiting.isEmpty)
    }

    @Test func aCutShortFileIsRefused() {
        #expect(throws: (any Error).self) { try ProfileList(data: Data(#"[{"name":"General","fol"#.utf8)) }
    }
}
