import Foundation
import Testing
import HushCore

@Suite struct ZapListTests {
    @Test func aZapIsSavedOncePerSiteWithoutWww() {
        var list = ZapList()
        list.add("#banner", for: "www.Example.com")
        list.add("#banner", for: "example.com")
        list.add("body > p:nth-of-type(2)", for: "example.com")
        #expect(list.sites == ["example.com": ["#banner", "body > p:nth-of-type(2)"]])
        #expect(list.selectors(for: "WWW.example.com") == ["#banner", "body > p:nth-of-type(2)"])
        #expect(list.selectors(for: "news.example.com") == [])
    }

    @Test func undoTakesTheLastZapAndDropsAnEmptySite() {
        var list = ZapList(sites: ["example.com": ["#a", "#b"], "other.org": ["#c"]])
        #expect(list.undo(for: "www.example.com") == "#b")
        #expect(list.undo(for: "example.com") == "#a")
        #expect(list.undo(for: "example.com") == nil)
        #expect(list.sites == ["other.org": ["#c"]])
    }

    // A page's CSS parser drops a rule it can't read, so each selector gets its own rule and a bad one hides nothing else.
    @Test func cssHasOneRulePerSelector() {
        #expect(ZapList.css(["#a", "div > p:nth-of-type(2)"]) ==
            "#a { display: none !important; }\ndiv > p:nth-of-type(2) { display: none !important; }")
        #expect(ZapList.css([]) == "")
    }

    @Test func aHostWithNoSiteKeepsNothing() {
        var list = ZapList()
        list.add("#a", for: "  ")
        #expect(list.sites.isEmpty)
        #expect(list.undo(for: "") == nil)
    }

    @Test func theListRoundTripsThroughJSON() throws {
        let list = ZapList(sites: ["example.com": ["#a"]])
        let data = try JSONEncoder().encode(list)
        #expect(try JSONDecoder().decode(ZapList.self, from: data) == list)
    }
}
