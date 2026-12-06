import Foundation
import Testing
import HushCore

@Suite struct SiteListTests {
    @Test func sitesSplitOnCommasSpacesAndNewLines() {
        #expect(SiteList.parse("example.edu, canvas.instructure.com\nmail.example.edu  gradescope.com") ==
            ["example.edu", "canvas.instructure.com", "mail.example.edu", "gradescope.com"])
    }

    @Test func aPastedURLKeepsOnlyItsHost() {
        #expect(SiteList.parse("https://Linear.app/acme/issue/ENG-1?x=1") == ["linear.app"])
        #expect(SiteList.parse("http://localhost:3000/") == ["localhost"])
        #expect(SiteList.parse("figma.com/file/abc") == ["figma.com"])
    }

    // A site covers its subdomains, so www. and *. add nothing.
    @Test func wwwAndWildcardPrefixesDrop() {
        #expect(SiteList.parse("www.example.edu *.office.example") == ["example.edu", "office.example"])
    }

    @Test func repeatsAndEmptyEntriesDrop() {
        #expect(SiteList.parse(" , example.edu,, EXAMPLE.edu ,https://example.edu/") == ["example.edu"])
        #expect(SiteList.parse("   ") == [])
    }

    @Test func claimingASiteMovesItToOneSpace() {
        let spaces = [Space(id: "general", name: "General", sites: ["canvas.example.edu", "x.com"]),
                      Space(id: "campus", name: "Campus", sites: ["example.edu"])]
        let claimed = SiteList.claim("www.Canvas.example.edu", for: "campus", in: spaces)
        #expect(claimed.map(\.sites) == [["x.com"], ["example.edu", "canvas.example.edu"]])
        #expect(SiteList.claim("canvas.example.edu", for: "campus", in: claimed) == claimed)
        #expect(SiteList.claim("  ", for: "campus", in: spaces) == spaces)
    }

    @Test func textJoinsWithCommas() {
        #expect(SiteList.text(["example.edu", "gradescope.com"]) == "example.edu, gradescope.com")
        #expect(SiteList.parse(SiteList.text(["example.edu", "gradescope.com"])) == ["example.edu", "gradescope.com"])
    }
}
