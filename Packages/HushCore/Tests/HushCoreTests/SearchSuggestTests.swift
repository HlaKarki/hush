import Foundation
import Testing
import HushCore

@Suite struct SearchSuggestTests {
    private let youtube = SiteSearch.starters.first { $0.keyword == "youtube.com" }!
    private let wikipedia = SiteSearch.starters.first { $0.keyword == "wikipedia.org" }!
    private let github = SiteSearch.starters.first { $0.keyword == "github.com" }!

    @Test func plainTextAndBareHostsAskWhileAddressesThatCanHoldPrivateDataDoNot() {
        for text in ["weather", "what is 2.5", "c# tutorial", "github.com", "http://example.com", "https://example.com/", "  café  "] {
            #expect(SearchSuggest.suitable(text), "\(text)")
        }
        for text in ["", "   ", "github.com/sam/private", "example.com/?token=1", "example.com#top", "https://example.com/inbox",
                     "http://user:pass@example.com", "file:///Users", "chrome://settings", "about:blank", "localhost:3000",
                     "127.0.0.1:8080", "127.0.0.1:8080/sec"] {
            #expect(!SearchSuggest.suitable(text), "\(text)")
        }
    }

    @Test func theTypedRowAsksGoogleAndAStarterSiteAsksItsOwnServer() {
        #expect(SearchSuggest.endpoint(for: "cats & dogs", site: nil, origin: nil)?.absoluteString
                == "https://www.google.com/complete/search?client=firefox&q=cats+%26+dogs")
        #expect(SearchSuggest.endpoint(for: "lofi", site: youtube, origin: nil)?.absoluteString
                == "https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&q=lofi")
        #expect(SearchSuggest.endpoint(for: "cats", site: wikipedia, origin: nil)?.absoluteString
                == "https://en.wikipedia.org/w/api.php?action=opensearch&namespace=0&search=cats")
        #expect(SearchSuggest.endpoint(for: "hush", site: github, origin: nil) == nil)
        #expect(SearchSuggest.endpoint(for: "  ", site: nil, origin: nil) == nil)
    }

    @Test func aSiteKeepsItsServerWhateverItsTemplateLooksLike() {
        let chromium = SearchSite(name: "Wikipedia", keyword: "www.wikipedia.org",
                                  template: "https://en.wikipedia.org/w/index.php?title=Special:Search&search=%7BsearchTerms%7D")
        #expect(SearchSuggest.endpoint(for: "cats", site: chromium, origin: nil)?.host() == "en.wikipedia.org")
        let own = SearchSite(name: "Fixture", keyword: "fixture.test", template: "http://127.0.0.1:9/lookup?q=%s")
        #expect(SearchSuggest.endpoint(for: "cats", site: own, origin: nil) == nil)
    }

    @Test func aTestServerTakesTheOriginAndKeepsThePathAndQuery() {
        let origin = URL(string: "http://127.0.0.1:4567")!
        #expect(SearchSuggest.endpoint(for: "cats", site: nil, origin: origin)?.absoluteString
                == "http://127.0.0.1:4567/complete/search?client=firefox&q=cats")
        #expect(SearchSuggest.endpoint(for: "cats", site: wikipedia, origin: URL(string: "http://127.0.0.1:4567/")!)?.absoluteString
                == "http://127.0.0.1:4567/w/api.php?action=opensearch&namespace=0&search=cats")
    }

    @Test func anOpenSearchAnswerGivesItsTerms() {
        let google = #"["café",["café latte","café"],[],{"google:suggestsubtypes":[[512],[512]]}]"#
        #expect(SearchSuggest.terms(from: Data(google.utf8)) == ["café latte", "café"])
        let wiki = #"["cats",["Cat","Cats (musical)"],["",""],["https://en.wikipedia.org/wiki/Cat","https://en.wikipedia.org/wiki/Cats_(musical)"]]"#
        #expect(SearchSuggest.terms(from: Data(wiki.utf8)) == ["Cat", "Cats (musical)"])
        #expect(SearchSuggest.terms(from: Data(")]}'\n[\"a\",[\"ab\",3,\"ac\"]]".utf8)) == ["ab", "ac"])
        let latin = "[\"caf\u{e9}\",[\"caf\u{e9} au lait\"]]".data(using: .isoLatin1)!
        #expect(SearchSuggest.terms(from: latin, charset: "ISO-8859-1") == ["café au lait"])
        for bad in ["{}", "[1,2]", "[\"a\"]", "not json", ""] { #expect(SearchSuggest.terms(from: Data(bad.utf8)) == nil, "\(bad)") }
    }

    @Test func suggestionsLeaveOutTheTypedTextAndRepeatsAndSearchGoogleLikeTheTypedRow() {
        let found = SearchSuggest.suggestions(["Café", "café latte", "café latte", " ", "café mocha"], for: "café ", site: nil)
        #expect(found.map(\.text) == ["café latte", "café mocha"])
        #expect(found[0] == Suggestion(url: AddressInput.search("café latte")!.absoluteString, text: "café latte", detail: "",
                                       kind: "search-suggest", relevance: SearchSuggest.relevance(0), canBeDefault: false))
        #expect(found[1].relevance == SearchSuggest.relevance(1))
        #expect(found[0].url == CommandRows.typed("café latte").map { row -> String in
            guard case .open(let url) = row.action else { return "" }
            return url
        })
        let many = SearchSuggest.suggestions((1...9).map { "term \($0)" }, for: "term", site: nil)
        #expect(many.count == SearchSuggest.limit)
    }

    @Test func aSiteSuggestionSearchesThatSite() {
        let found = SearchSuggest.suggestions(["Cats (musical)"], for: "cats", site: wikipedia)
        #expect(found.map(\.url) == ["https://en.wikipedia.org/w/index.php?search=Cats+(musical)"])
    }
}
