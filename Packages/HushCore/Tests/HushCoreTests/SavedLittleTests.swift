import CoreGraphics
import Foundation
import Testing
import HushCore

private func little(_ space: String, _ url: String, window: Int? = nil) -> SavedLittle {
    SavedLittle(space: space, url: url, frame: WindowFrame(CGRect(x: 100, y: 200, width: 760, height: 620)), window: window)
}

@Suite struct SavedLittleTests {
    @Test func theLittleWindowsReopenInTheOrderTheUserOpenedThem() {
        let saved = [little("general", "https://one.test/a", window: 7), little("campus", "https://two.test/"), little("general", "https://three.test/")]
        #expect(SavedLittle.reopen(saved, spaces: ["general", "campus"]) == saved)
    }

    @Test func aLittleWindowWhoseSpaceIsGoneStaysClosed() {
        let saved = [little("general", "https://one.test/"), little("gone", "https://two.test/", window: 3)]
        #expect(SavedLittle.reopen(saved, spaces: ["general"]) == [saved[0]])
    }

    @Test func anAddressChromiumActsOnBeforeACommitStaysClosed() {
        let saved = [little("general", "chrome://crash"), little("general", "chrome://quit/", window: 2), little("general", "javascript:alert(1)"),
                     little("general", "chrome://settings")]
        #expect(SavedLittle.reopen(saved, spaces: ["general"]) == [saved[3]])
    }

    @Test func anAddressThatDoesNotParseStaysClosed() {
        let saved = [little("general", ""), little("general", "two words"), little("general", "no-scheme"), little("general", "about:blank")]
        #expect(SavedLittle.reopen(saved, spaces: ["general"]) == [saved[3]])
    }

    @Test func aTabsFileKeepsItsLittleWindowsAndAnOldOneHasNone() throws {
        var file = TabsFile(active: "general")
        file.littles = [little("general", "https://one.test/", window: 42), little("campus", "https://two.test/")]
        let back = try JSONDecoder().decode(TabsFile.self, from: JSONEncoder().encode(file))
        #expect(back.littles == file.littles)
        #expect(back.littles?[0].frame.rect == CGRect(x: 100, y: 200, width: 760, height: 620))
        let old = try JSONDecoder().decode(TabsFile.self, from: Data(#"{"version":1,"spaces":{}}"#.utf8))
        #expect(old.littles == nil)
    }
}
