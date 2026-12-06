import Foundation
import Testing
import HushCore

@Suite struct LinkRouterTests {
    private let spaces = [
        Space(id: "general", name: "General"),
        Space(id: "campus", name: "Campus", sites: ["example.edu"]),
        Space(id: "office", name: "Office", sites: ["*.office.example", "Linear.app"]),
        Space(id: "personal", name: "Personal", sites: ["linear.app"]),
    ]

    private func route(_ url: String, from current: String = "general") -> String {
        LinkRouter.space(for: URL(string: url)!, in: spaces, current: current)
    }

    @Test func aSiteMatchesItsHostAndEverySubdomain() {
        #expect(route("https://example.edu/") == "campus")
        #expect(route("https://canvas.EXAMPLE.edu/courses") == "campus")
        #expect(route("https://app.office.example/") == "office")
        #expect(route("https://office.example/") == "office")
    }

    @Test func lookalikeHostsStayInTheCurrentSpace() {
        #expect(route("https://notexample.edu/") == "general")
        #expect(route("https://example.edu.evil.test/") == "general")
        #expect(route("https://example.com/", from: "campus") == "campus")
    }

    @Test func theCurrentSpaceWinsWhenItAlsoMatches() {
        #expect(route("https://linear.app/acme") == "office")
        #expect(route("https://linear.app/acme", from: "personal") == "personal")
    }

    // The user's "Always Open canvas.example.edu in Campus" has to beat a broader example.edu elsewhere, even from that other Space.
    @Test func theMostSpecificSiteWinsOverTheCurrentSpace() {
        let spaces = [Space(id: "general", name: "General", sites: ["example.edu"]), Space(id: "campus", name: "Campus", sites: ["canvas.example.edu"])]
        let route = { (url: String) in LinkRouter.space(for: URL(string: url)!, in: spaces, current: "general") }
        #expect(route("https://canvas.example.edu/courses") == "campus")
        #expect(route("https://files.canvas.example.edu/") == "campus")
        #expect(route("https://www.example.edu/") == "general")
    }

    @Test func matchedNamesOnlyASpaceWhoseSitesMatch() {
        let matched = { (url: String, current: String) in LinkRouter.matched(URL(string: url)!, in: spaces, current: current) }
        #expect(matched("https://canvas.example.edu/", "general") == "campus")
        #expect(matched("https://linear.app/acme", "personal") == "personal")
        #expect(matched("https://linear.app/acme", "general") == "office")
        #expect(matched("https://example.com/", "campus") == nil)
        #expect(matched("about:blank", "campus") == nil)
    }

    @Test func aURLWithNoHostStaysInTheCurrentSpace() {
        #expect(route("about:blank", from: "campus") == "campus")
        #expect(route("file:///Users/sam/page.html", from: "office") == "office")
    }
}
