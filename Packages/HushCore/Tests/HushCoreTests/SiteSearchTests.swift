import Foundation
import Testing
import HushCore

@Suite struct SiteSearchTests {
    // A fresh Chromium profile's search engines plus starters, with the templates percent-encoded the way Chromium stores them.
    private let sites = [
        SearchSite(name: "Google", keyword: "google.com",
                   template: "https://www.google.com/search?q=%7BsearchTerms%7D&sourceid=chrome&ie=UTF-8"),
        SearchSite(name: "Microsoft Bing", keyword: "bing.com", template: "https://www.bing.com/search?q=%7BsearchTerms%7D"),
        SearchSite(name: "YouTube", keyword: "youtube.com", template: "https://www.youtube.com/results?search_query=%7BsearchTerms%7D"),
        SearchSite(name: "Google Maps", keyword: "maps.google.com", template: "https://www.google.com/maps/search/%7BsearchTerms%7D"),
        SearchSite(name: "X", keyword: "x.com", template: "https://x.com/search?q=%7BsearchTerms%7D"),
        SearchSite(name: "Wikipedia", keyword: "www.wikipedia.org", template: "https://en.wikipedia.org/w/index.php?search=%s"),
    ]

    @Test func theStartOfAKeywordOrNameMatchesOneSite() {
        #expect(SiteSearch.match("youtu", in: sites)?.keyword == "youtube.com")
        #expect(SiteSearch.match("YouTube.com", in: sites)?.keyword == "youtube.com")
        #expect(SiteSearch.match("bing", in: sites)?.keyword == "bing.com")
        #expect(SiteSearch.match("micro", in: sites)?.keyword == "bing.com")
        #expect(SiteSearch.match("maps", in: sites)?.keyword == "maps.google.com")
        #expect(SiteSearch.match("wiki", in: sites)?.keyword == "www.wikipedia.org")
    }

    @Test func oneLetterMatchesOnlyAWholeFirstLabel() {
        #expect(SiteSearch.match("x", in: sites)?.keyword == "x.com")
        #expect(SiteSearch.match("y", in: sites) == nil)
    }

    @Test func aWholeLabelBeatsAKeywordPrefixAndThatBeatsAName() {
        #expect(SiteSearch.match("google", in: sites)?.keyword == "google.com")
        #expect(SiteSearch.match("goo", in: sites)?.keyword == "google.com")
        let twins = [SearchSite(name: "Docs", keyword: "docs.example.com", template: "https://docs.example.com/?q=%s"),
                     SearchSite(name: "Doc", keyword: "doc.io", template: "https://doc.io/?q=%s")]
        #expect(SiteSearch.match("do", in: twins)?.keyword == "doc.io")
    }

    @Test func spacesOrNoMatchGiveNothing() {
        #expect(SiteSearch.match("youtube cats", in: sites) == nil)
        #expect(SiteSearch.match("  ", in: sites) == nil)
        #expect(SiteSearch.match("zzz", in: sites) == nil)
        #expect(SiteSearch.match("youtube.com/feed", in: sites) == nil)
    }

    @Test func theQueryFillsTheTemplateTheWayChromiumDoes() {
        let youtube = sites[2]
        #expect(SiteSearch.url(for: "cats and dogs", on: youtube)?.absoluteString
                == "https://www.youtube.com/results?search_query=cats+and+dogs")
        #expect(SiteSearch.url(for: " a&b=c+d/é ", on: youtube)?.absoluteString
                == "https://www.youtube.com/results?search_query=a%26b%3Dc%2Bd%2F%C3%A9")
        #expect(SiteSearch.url(for: "x", on: sites[5])?.absoluteString == "https://en.wikipedia.org/w/index.php?search=x")
        #expect(SiteSearch.url(for: "x", on: SearchSite(name: "A", keyword: "a.test", template: "https://a.test/{searchTerms}"))?
                .absoluteString == "https://a.test/x")
    }

    @Test func anEmptyQueryOrAnotherTemplateParamGivesNoURL() {
        #expect(SiteSearch.url(for: "  ", on: sites[2]) == nil)
        let google = SearchSite(name: "G", keyword: "g.test", template: "{google:baseURL}search?q={searchTerms}")
        #expect(SiteSearch.url(for: "cats", on: google) == nil)
        #expect(SiteSearch.match("g.test", in: [google]) == nil)
    }

    @Test func seedsAreTheStartersTheProfileLacks() {
        let have = [SearchSite(name: "Mine", keyword: "YouTube.com", template: "https://example.com/?q=%s")]
        let seeds = SiteSearch.seeds(have: have)
        #expect(!seeds.contains { $0.keyword == "youtube.com" })
        #expect(seeds.count == SiteSearch.starters.count - 1)
        #expect(SiteSearch.starters.allSatisfy { $0.template.contains("%s") && SiteSearch.url(for: "q", on: $0) != nil })
    }
}
