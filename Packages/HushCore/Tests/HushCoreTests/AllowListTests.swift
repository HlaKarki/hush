import Foundation
import Testing
import HushCore

@Suite struct AllowListTests {
    private func allows(_ entries: [String], _ url: String) -> Bool {
        AllowList(entries).allows(URL(string: url)!)
    }

    @Test(arguments: [
        "https://example.edu/", "http://example.edu/login", "https://courses.example.edu/list", "https://login.sso.example.edu:8443/sso",
        "https://EXAMPLE.edu/x",
    ])
    func aHostAllowsItselfAndItsSubdomainsOverTheWeb(url: String) {
        #expect(allows(["example.edu"], url))
        #expect(allows(["*.example.edu"], url))
    }

    @Test(arguments: ["https://evilexample.edu/", "https://example.edu.evil.com/", "ftp://example.edu/", "file:///Users/sam/example.edu"])
    func lookalikesAndOtherSchemesAreBlocked(url: String) {
        #expect(!allows(["example.edu"], url))
    }

    @Test func anOriginAllowsOnlyThatSchemeHostAndPort() {
        let list = ["https://example.edu", "http://127.0.0.1:4100"]
        #expect(allows(list, "https://example.edu/a"))
        #expect(allows(list, "https://example.edu:443/a"))
        #expect(!allows(list, "http://example.edu/a"))
        #expect(!allows(list, "https://courses.example.edu/a"))
        #expect(allows(list, "http://127.0.0.1:4100/form"))
        #expect(!allows(list, "http://127.0.0.1:4200/form"))
    }

    @Test func aStarAllowsEverythingAndAboutPagesAreAlwaysAllowed() {
        #expect(allows(["*"], "https://anything.example/"))
        #expect(allows([], "about:blank"))
        #expect(allows(["example.edu"], "about:srcdoc"))
        #expect(!allows([], "https://example.edu/"))
    }

    @Test(arguments: ["file:///etc/hosts", "file://localhost/etc/hosts", "FILE:///etc/hosts", "file:/etc/hosts"])
    func noEntryAllowsAFile(url: String) {
        #expect(!allows(["*"], url))
        #expect(!allows(["*", "localhost", "file://localhost"], url))
    }

    @Test(arguments: ["", "https://example.edu/path", "example.edu/path", "a.*.com", "https://", "*example.edu", "campus edu", "file://localhost", "FILE://localhost"])
    func entriesThatArentHostsOrOriginsAreRejected(entry: String) {
        #expect(AllowList.problem(with: entry) != nil)
    }

    @Test(arguments: ["*", "example.edu", "*.example.edu", "https://example.edu", "http://127.0.0.1:4100", "localhost"])
    func hostsAndOriginsAreAccepted(entry: String) {
        #expect(AllowList.problem(with: entry) == nil)
    }

    @Test func aBlobTakesTheAnswerOfTheOriginThatMadeIt() {
        #expect(allows(["example.edu"], "blob:https://courses.example.edu/3f1c"))
        #expect(allows(["http://127.0.0.1:4100"], "blob:http://127.0.0.1:4100/3f1c"))
        #expect(!allows(["http://127.0.0.1:4100"], "blob:http://127.0.0.1:4200/3f1c"))
        #expect(!allows(["example.edu"], "blob:https://evil.com/example.edu"))
        #expect(!allows(["example.edu"], "blob:blob:https://example.edu/3f1c"))
        #expect(!allows(["example.edu"], "blob:about:blank"))
        #expect(!allows(["example.edu"], "blob:null/3f1c"))
        #expect(allows(["*"], "blob:null/3f1c"))
    }
}
