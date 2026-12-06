import Foundation
import Testing
import HushCore

@Suite struct ExtensionStorageTests {
    private let library = URL(fileURLWithPath: "/Users/someone/Library", isDirectory: true)
    private let gone = UUID(uuidString: "0e8f3c1a-52b7-4d19-9c3e-7a61d2f4b8c0")!

    @Test func aControllersFolderSitsWhereWebKitPutsIt() {
        let folder = ExtensionStorage.folder(library: library, bundleID: "dev.hla.hush.webkit", controller: gone)
        #expect(folder?.path == "/Users/someone/Library/WebKit/dev.hla.hush.webkit/WebExtensions/0E8F3C1A-52B7-4D19-9C3E-7A61D2F4B8C0")
    }

    // A bundle id that is more than one folder name would point the path somewhere else, so it names no folder.
    @Test(arguments: ["", ".", "..", "dev.hla/hush", "../Safari", "dev.hla.hush/"])
    func aBundleIDThatIsNoFolderNameNamesNoFolder(bundleID: String) {
        #expect(ExtensionStorage.folder(library: library, bundleID: bundleID, controller: gone) == nil)
    }

    @Test func onlyAPlainIDNamesAnExtensionsFolder() {
        let storage = URL(fileURLWithPath: "/box/General/WebExtensions", isDirectory: true)
        #expect(ExtensionStorage.folder(in: storage, of: "dpeknicmdffkgbnifcphaklapkkpefof")?.path == "/box/General/WebExtensions/dpeknicmdffkgbnifcphaklapkkpefof")
        for bad in ["", ".", "..", "../General", "a/b", "ABC", "a b", String(repeating: "a", count: 65)] {
            #expect(ExtensionStorage.folder(in: storage, of: bad) == nil, "\(bad)")
        }
    }

    @Test func aLoadSweepsTheFolderOfEachRemovedIDThatIsNotInstalledAgain() {
        let storage = URL(fileURLWithPath: "/box/General/WebExtensions", isDirectory: true)
        let swept = ExtensionStorage.leftovers(["bbbb", "aaaa", "../General", "cccc", "aaaa"], installed: ["cccc", "dddd"], in: storage)
        #expect(swept.map { $0.id } == ["aaaa", "bbbb"])
        #expect(swept.map { $0.folder.path } == ["/box/General/WebExtensions/aaaa", "/box/General/WebExtensions/bbbb"])
        #expect(ExtensionStorage.leftovers([], installed: ["cccc"], in: storage).isEmpty)
    }
}
