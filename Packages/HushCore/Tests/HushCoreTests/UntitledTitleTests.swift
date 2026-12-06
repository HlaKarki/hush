import Foundation
import Testing
import HushCore

@Suite struct UntitledTitleTests {
    @Test(arguments: [
        ("http://127.0.0.1:50878/untitled", "127.0.0.1:50878/untitled"),
        ("http://127.0.0.1:50878/clips/a%20clip.webm", "127.0.0.1:50878/clips/a clip.webm"),
        ("http://a.test/find?q=a%20b#top", "a.test/find?q=a b#top"),
        ("http://sam:secret@a.test/x", "a.test/x"),
        ("http://a.test/", "a.test"),
        ("http://a.test:8080/", "a.test:8080"),
        ("http://a.test/?q=1", "a.test/?q=1"),
        ("https://a.test/", "https://a.test"),
        ("https://a.test/x%2Fy", "https://a.test/x%2Fy"),
        ("about:blank", "about:blank"),
        ("chrome-extension://abc/page.html", "chrome-extension://abc/page.html"),
    ])
    func anAddressShowsWithoutHttpOrItsSignIn(url: String, title: String) {
        #expect(UntitledTitle.of(URL(string: url)!) == title)
    }

    @Test(arguments: [
        ("file:///Users/me/notes/My%20Page.html", "My Page.html"),
        ("file:///Users/me/page.html?from=a/b#c/d", "page.html?from=a/b#c/d"),
        ("file:///Users/me/notes/", ""),
    ])
    func aFileShowsItsName(url: String, title: String) {
        #expect(UntitledTitle.of(URL(string: url)!) == title)
    }
}
