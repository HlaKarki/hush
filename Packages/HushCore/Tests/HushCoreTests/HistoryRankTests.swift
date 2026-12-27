import Foundation
import Testing
import HushCore

@Suite struct HistoryRankTests {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    private func page(_ url: String, _ title: String = "", visits: Int = 1, typed: Int = 0, days: Double = 0) -> VisitedPage {
        VisitedPage(url: url, title: title, visits: visits, typed: typed, last: now.addingTimeInterval(-days * 86_400))
    }

    private func urls(_ text: String, _ pages: [VisitedPage]) -> [String] {
        HistoryRank.matches(text, in: pages, now: now).map(\.url)
    }

    private let garden = "https://example.com/garden/plans"
    private let second = "https://example.com/second"

    @Test func eachWordMatchesAtAWordStartInTheAddressOrTheTitle() {
        let pages = [page(garden, "Garden plans"), page(second, "Second")]
        #expect(urls("plan", pages) == [garden])
        #expect(urls("secon", pages) == [second])
        #expect(urls("lans", pages) == [])
        #expect(urls("cond", pages) == [])
        #expect(urls("GARDEN Exam", pages) == [garden])
        #expect(urls("garden second", pages) == [])
    }

    @Test func aWordThatStartsWithPunctuationOrATypedSchemeStillMatches() {
        let local = "http://127.0.0.1:8080/second"
        let pages = [page(local, "Second"), page("https://www.github.com/", "GitHub")]
        #expect(urls("/sec", pages) == [local])
        #expect(urls("127.0.0.1:8080/se", pages) == [local])
        #expect(urls("http://127.0.0.1:8080/se", pages) == [local])
        #expect(urls("www.git", pages) == ["https://www.github.com/"])
        #expect(urls("https://git", pages) == ["https://www.github.com/"])
        #expect(urls("ithub", pages) == [])
    }

    @Test func aPageTypedOftenComesBeforeOneVisitedOnceWithTheSameMatch() {
        let often = "https://b.example/planner"
        let pages = [page(garden, "Garden plans", days: 60), page(often, "Greenhouse planner", visits: 3, typed: 3, days: 60)]
        #expect(urls("plan", pages) == [often, garden])
    }

    // Chromium counts a typed visit as one and a half, so a typed page wins on equal visits and loses to one visited more often.
    @Test func aTypedVisitCountsHalfAgainSoMoreVisitsStillWin() {
        let typed = "https://b.example/planner"
        let equal = [page(garden, "Garden plans", visits: 2, days: 59), page(typed, "Greenhouse planner", visits: 2, typed: 2, days: 60)]
        #expect(urls("plan", equal) == [typed, garden])
        let more = [page(garden, "Garden plans", visits: 3, days: 30), page(typed, "Greenhouse planner", visits: 2, typed: 2, days: 30)]
        #expect(urls("plan", more) == [garden, typed])
    }

    // Chromium weighs each visit by its age and multiplies by the visit count, so many old visits can outweigh a few new ones.
    @Test func aRecentPageOutranksAnOldOneUntilTheOldOneHasMoreThanTwiceTheVisits() {
        let old = "https://example.com/recipes/soup"
        let new = "https://example.com/recipes/bread"
        let recent = page(new, "Bread recipes", visits: 2, days: 0.04)
        #expect(urls("recipes", [page(old, "Soup recipes", visits: 2, days: 90), recent]) == [new, old])
        #expect(urls("recipes", [page(old, "Soup recipes", visits: 3, days: 90), recent]) == [new, old])
        #expect(urls("recipes", [page(old, "Soup recipes", visits: 4, days: 90), recent]) == [old, new])
    }

    @Test func aPageSeenInTheLastFourDaysCountsAsNew() {
        let pages = [page("https://example.com/notes/a", "Notes", days: 0), page("https://example.com/notes/b", "Notes", days: 4)]
        let found = HistoryRank.matches("notes", in: pages, now: now)
        #expect(found.map(\.relevance) == [found[0].relevance, found[0].relevance])
        #expect(found.map(\.url) == ["https://example.com/notes/a", "https://example.com/notes/b"])
    }

    @Test func aWeakOldMatchSitsUnderSearchSuggestionsAndAStrongOneOverThem() {
        let weak = HistoryRank.matches("plan", in: [page(garden, "Garden plans", days: 90)], now: now)
        let strong = HistoryRank.matches("plan", in: [page("https://plants.example/", "Plants", visits: 3, typed: 3)], now: now)
        #expect(weak.count == 1 && strong.count == 1)
        #expect(weak[0].relevance < SearchSuggest.relevance(SearchSuggest.limit - 1))
        #expect(strong[0].relevance > SearchSuggest.relevance(0))
        #expect(strong[0].relevance <= 1399)
    }

    @Test func atMostSixRowsComeBackAndBlankTextMatchesNothing() {
        let pages = (1...9).map { page("https://example.com/notes/\($0)", "Notes \($0)", visits: $0) }
        #expect(HistoryRank.matches("notes", in: pages, now: now).map(\.title) == (4...9).reversed().map { "Notes \($0)" })
        #expect(urls("  ", pages) == [])
        #expect(urls("", pages) == [])
    }

    @Test func caseInTheQueryTheAddressOrTheTitleChangesNothing() {
        let shouted = "HTTPS://WWW.Example.COM/Garden/PLANS"
        #expect(urls("exam", [page(shouted)]) == [shouted])
        #expect(urls("https://www.EXAMPLE.com/gar", [page(shouted)]) == [shouted])
        #expect(urls("sHEd pLAns", [page(shouted, "The SHED")]) == [shouted])
    }

    @Test func textOutsideASCIIMatchesByWholeCharacters() {
        let cafe = "https://example.com/caf\u{E9}/menu"
        #expect(urls("CAF\u{C9}", [page(cafe)]) == [cafe])
        #expect(urls("cafe\u{301}", [page(second, "Caf\u{E9} menu")]) == [second])
        #expect(urls("cafe", [page(second, "Cafe\u{301} menu")]) == [])
        #expect(urls("menu", [page(second, "\u{6771}\u{4EAC} \u{2013} Menu")]) == [second])
        #expect(urls("menu", [page(second, "\u{6771}menu")]) == [])
        #expect(urls("kelvin", [page(second, "\u{212A}elvin")]) == [second])
        #expect(urls(";b", [page(second, "a\u{37E}b")]) == [second])
        #expect(urls("`b", [page(second, "a\u{1FEF}b")]) == [second])
        #expect(urls("\u{37E}b", [page(second, "a;b")]) == [second])
        #expect(urls("menu", [page(second, "\u{D4E}-menu")]) == [])
        #expect(urls("menu", [page(second, "\u{111C2}-menu")]) == [])
        #expect(urls("-menu", [page(second, "\u{2013} x-menu")]) == [second])
        #expect(urls("menu", [page(second, "\u{201C}Menu\u{201D}")]) == [second])
        #expect(urls("menu", [page(second, "\u{600}1menu")]) == [second])
        #expect(urls("\u{37E}b", [page("https://example.com/a;b")]) == ["https://example.com/a;b"])
    }

    @Test func aMatchCountsMostAtTheHostStartThenInTheHostThenInTheTitleThenInThePath() {
        func score(_ text: String, _ url: String, _ title: String = "") -> Int? {
            HistoryRank.matches(text, in: [page(url, title)], now: now).first?.relevance
        }
        let path = "https://example.com/notes"
        let scores = [score("notes", "https://WWW.notes.example/"), score("notes", "https://my.notes.example/"), score("notes", path, "Notes"), score("notes", path)]
            .compactMap { $0 }
        #expect(scores.count == 4 && zip(scores, scores.dropFirst()).allSatisfy { $0 > $1 })
        #expect(score("/notes", path) == score("notes", path))
        #expect(score("notes", "https://WWW.notes.example/") == score("notes", "https://notes.example/"))
    }

    @Test func aWordStartsAfterPunctuationAndNeverInsideLettersOrDigits() {
        let pages = [page(second, "Swift6 beta (preview) v2.1_final")]
        for start in ["swift6", "beta", "preview", "v2", "1", "final", "(pre", "_fin", ".1"] { #expect(urls(start, pages) == [second]) }
        for inside in ["6", "2", "wift6", "review"] { #expect(urls(inside, pages) == []) }
    }

    @Test func equalRelevancePutsTheLatestVisitFirstAndThenTheAddressInOrder() {
        let pages = ["d", "b", "c", "a"].map { page("https://example.com/notes/\($0)", days: $0 == "c" ? 1 : 2) }
        #expect(urls("notes", pages) == ["c", "a", "b", "d"].map { "https://example.com/notes/\($0)" })
    }

    @Test func aBareHostFillsAfterOneTypedVisitAndAPathOnlyAfterTwo() {
        let pages = [page("https://www.github.com/", "GitHub", typed: 1), page("http://127.0.0.1:8080/second", "Second", visits: 2, typed: 1)]
        #expect(HistoryRank.fill("git", in: pages) == HistoryRank.Fill(url: "https://www.github.com/", title: "GitHub", rest: "hub.com"))
        #expect(HistoryRank.fill("127.0.0.1:8080/se", in: pages) == nil)
        let twice = [page("http://127.0.0.1:8080/second", "Second", visits: 2, typed: 2)]
        #expect(HistoryRank.fill("127.0.0.1:8080/se", in: twice)?.rest == "cond")
    }

    @Test func aFillNeedsTheTypedTextAtTheStartWithNoSpaceAndPicksTheMostTyped() {
        let pages = [page("https://github.com/", "GitHub", typed: 1), page("https://gist.github.com/", "Gist", visits: 5, typed: 4),
                     page("https://example.com/", "Example")]
        #expect(HistoryRank.fill("gi", in: pages)?.url == "https://gist.github.com/")
        #expect(HistoryRank.fill("ithub", in: pages) == nil)
        #expect(HistoryRank.fill("git hub", in: pages) == nil)
        #expect(HistoryRank.fill("exa", in: pages) == nil)
        #expect(HistoryRank.fill("github.com", in: pages) == nil)
    }

    @Test func aFillKeepsTheAddressesOwnCaseAndTheFirstOfEquals() {
        let pages = [page("https://www.Caf\u{E9}.example/A", "First", visits: 3, typed: 2), page("https://caf\u{E9}.example/B", "Second", visits: 3, typed: 2)]
        #expect(HistoryRank.fill("CAF\u{C9}.ex", in: pages) == HistoryRank.Fill(url: "https://www.Caf\u{E9}.example/A", title: "First", rest: "ample/A"))
        let plain = [page("https://www.Notes.example/A", "First", visits: 3, typed: 2), page("https://notes.example/B", "Second", visits: 3, typed: 2)]
        #expect(HistoryRank.fill("NOTES.ex", in: plain) == HistoryRank.Fill(url: "https://www.Notes.example/A", title: "First", rest: "ample/A"))
    }
}
