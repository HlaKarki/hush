import Foundation
import Testing
import HushCore

@Suite struct AddressInputTests {
    @Test(arguments: [
        ("github.com", "https://github.com"),
        ("https://example.com/a?b=1", "https://example.com/a?b=1"),
        ("about:blank", "about:blank"),
        ("data:text/html,hi", "data:text/html,hi"),
        ("localhost:3000", "http://localhost:3000"),
        ("localhost", "http://localhost"),
        ("127.0.0.1:8080/x", "http://127.0.0.1:8080/x"),
        ("  docs.rs/serde  ", "https://docs.rs/serde"),
    ])
    func addressesOpenAsURLs(input: String, expected: String) {
        #expect(AddressInput.resolve(input)?.absoluteString == expected)
    }

    @Test(arguments: ["hello world", "swift 6.2 release notes", "rust"])
    func everythingElseSearches(input: String) throws {
        let url = try #require(AddressInput.resolve(input))
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
        #expect(url.host == "www.google.com")
        #expect(query == input)
    }

    // Arc's sidebar shows a page's site, so the path, query and www. stay hidden until the user edits the address.
    @Test(arguments: [
        ("https://www.example.dev/blog/post?ref=x#top", "example.dev"),
        ("https://docs.rs/serde", "docs.rs"),
        ("http://localhost:3000/app", "localhost:3000"),
        ("http://127.0.0.1:54216/second", "127.0.0.1:54216"),
        ("about:blank", "about:blank"),
        ("file:///Users/sam/notes.html", "file:///Users/sam/notes.html"),
        ("arc://history/", "chrome://history"),
        ("arc://settings/clearBrowserData", "chrome://settings/clearBrowserData"),
        ("arc://extensions/?id=abc", "chrome://extensions/?id=abc"),
    ])
    func theSidebarShowsTheSite(url: String, shown: String) throws {
        #expect(AddressInput.display(try #require(URL(string: url))) == shown)
    }

    @Test(arguments: [
        ("arc://history/", "chrome://history/"),
        ("https://www.example.dev/blog/post?ref=x#top", "https://www.example.dev/blog/post?ref=x#top"),
    ])
    func editingShowsTheWholeURL(url: String, shown: String) throws {
        #expect(AddressInput.full(try #require(URL(string: url))) == shown)
    }

    @Test func blankInputOpensNothing() {
        #expect(AddressInput.resolve("   ") == nil)
    }

    @Test func thePageTitleFollowsTheSiteWithoutTheSitesOwnName() {
        let title = { (text: String?, url: String) in AddressInput.title(text, for: URL(string: url)!) }
        #expect(title("Example", "https://login.example.com/login") == "Example")
        #expect(title("Billing | Example", "https://example.com/app/billing") == "Billing")
        #expect(title("  Inbox (3) - Gmail ", "https://mail.google.com/mail/u/0/") == "Inbox (3) - Gmail")
    }

    @Test func aTitleThatOnlyRepeatsTheAddressIsLeftOut() {
        let title = { (text: String?, url: String) in AddressInput.title(text, for: URL(string: url)!) }
        #expect(title("github.com/login/oauth/authorize", "https://github.com/login/oauth/authorize") == nil)
        #expect(title("https://www.example.com/a", "https://www.example.com/a") == nil)
        #expect(title("example.com", "https://www.example.com/") == nil)
        #expect(title("", "https://example.com/") == nil)
        #expect(title(nil, "https://example.com/") == nil)
        #expect(title("Settings", "arc://settings/") == nil)
    }
}
