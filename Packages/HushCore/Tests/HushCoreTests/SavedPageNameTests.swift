import Foundation
import Testing
import HushCore

@Suite struct SavedPageNameTests {
    private func name(_ title: String?, _ url: String? = "https://www.example.com/docs/guide.html") -> String {
        SavedPageName.name(title: title, url: url.flatMap(URL.init(string:)), type: "webarchive")
    }

    @Test func aPageIsNamedAfterItsTitle() {
        #expect(name("Frame") == "Frame.webarchive")
        #expect(name("  Frame  ") == "Frame.webarchive")
    }

    @Test func charactersAFileNameCantHoldBecomeUnderscores() {
        #expect(name("a/b: c") == "a_b_ c.webarchive")
        #expect(name("tab\there") == "tab_here.webarchive")
        #expect(name(".profile") == "profile.webarchive")
    }

    @Test func aPageWithNoTitleOrOneThatRepeatsItsAddressIsNamedAfterItsAddress() {
        #expect(name("") == "guide.webarchive")
        #expect(name("https://www.example.com/docs/guide.html") == "guide.webarchive")
        #expect(name(nil, "https://www.example.com/") == "example.com.webarchive")
        #expect(name("   ", nil) == "Page.webarchive")
    }

    @Test func aLongTitleIsCutSoTheNameFitsTheDisk() {
        let saved = name(String(repeating: "é", count: 300))
        #expect(saved.utf8.count <= 255)
        #expect(saved.hasSuffix(".webarchive"))
        #expect(saved.hasPrefix("éé"))
    }

    private func file(_ url: String, _ mime: String) -> String { SavedPageName.file(url: URL(string: url), mime: mime) }

    @Test func aFileShownOnItsOwnKeepsAnExtensionSomeTypeOwns() {
        #expect(file("https://example.com/rfc/rfc9110.txt.pdf", "text/plain") == "rfc9110.txt.pdf")
        #expect(file("https://example.com/x/data.json", "text/plain") == "data.json")
        #expect(file("https://example.com/doc.pdf", "application/pdf") == "doc.pdf")
        #expect(file("https://example.com/x/a%20b.txt", "text/plain") == "a b.txt")
        #expect(file("https://example.com/x/page.html", "text/plain") == "page.html")
    }

    @Test func aTextFileWhoseExtensionNoTypeOwnsGetsItsTypesExtension() {
        #expect(file("https://example.com/x/x.weird", "text/plain") == "x.weird.txt")
        #expect(file("https://example.com/x/x.weird", "text/css") == "x.weird.css")
        #expect(file("https://example.com/x/x.weird", "application/octet-stream") == "x.weird")
    }

    @Test func aFileWithNoExtensionTakesItsTypesOwn() {
        #expect(file("https://example.com/x/notes", "text/plain") == "notes.txt")
        #expect(file("https://example.com/x/notes", "application/json") == "notes.json")
    }
}
