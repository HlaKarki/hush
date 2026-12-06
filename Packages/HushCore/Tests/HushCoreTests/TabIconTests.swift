import Foundation
import Testing
import HushCore

@Suite struct TabIconTests {
    private let page = URL(string: "https://example.com:8443/docs/page?x=1#top")!

    private func link(_ href: String, rel: String = "icon", sizes: String = "", media: Bool = true) -> TabIcon.Link {
        TabIcon.Link(rel: rel, href: href.isEmpty ? "" : "https://example.com/" + href, sizes: sizes, media: media)
    }

    private func close(_ scores: [Float], _ expected: [Double]) -> Bool {
        scores.count == expected.count && zip(scores, expected).allSatisfy { abs(Double($0) - $1) < 1e-5 }
    }

    private func picked(_ links: [TabIcon.Link]) -> [String] {
        TabIcon.candidates(links, page: page).map { $0.url.lastPathComponent }
    }

    @Test func onlyAnIconTokenThatComesLastMakesATabIcon() {
        let links = [link("a.png", rel: "shortcut icon"), link("b.png", rel: "ICON"), link("c.png", rel: "apple-touch-icon"),
                     link("d.png", rel: "icon apple-touch-icon"), link("e.png", rel: "apple-touch-icon icon"), link("f.png", rel: "apple-touch-icon-precomposed"),
                     link("g.png", rel: "stylesheet")]
        #expect(picked(links) == ["e.png", "b.png", "a.png"])
    }

    @Test func iconsThatTieGoLastFirstAndAnEmptyHrefOrAMediaMissIsSkipped() {
        let links = [link("a.png"), link(""), link("b.png", media: false), link("c.png"), link("d.png")]
        #expect(picked(links) == ["d.png", "c.png", "a.png"])
    }

    @Test func threeSizesPutTheOneNearest16And32First() {
        let candidates = TabIcon.candidates([link("16.png", sizes: "16x16"), link("32.png", sizes: "32x32"), link("192.png", sizes: "192x192")], page: page)
        #expect(candidates.map { $0.url.lastPathComponent } == ["32.png", "16.png", "192.png"])
        #expect(close(candidates.map(\.score), [0.5775, 0.5525, (16.0 / 192 * 0.01 + (32.0 / 192 * 0.01 + 0.15)) / 2]))
    }

    @Test func anyAndNoSizesScoreAsHighAsAnExactFitSoTheyAreTriedFirst() {
        let links = [link("any.svg", sizes: "any"), link("both.ico", sizes: "16x16 32x32"), link("plain.ico"), link("32.png", sizes: "32x32")]
        let candidates = TabIcon.candidates(links, page: page)
        #expect(candidates.map { $0.url.lastPathComponent } == ["plain.ico", "both.ico", "any.svg", "32.png"])
        #expect(candidates.prefix(3).allSatisfy { $0.score == 1 })
    }

    @Test func sizesBlinkCantReadAreSkipped() {
        let links = [link("bad.png", sizes: "016x16 16x16px 16x x16 0x0 16x16x16 big"), link("32.png", sizes: "32X32")]
        let candidates = TabIcon.candidates(links, page: page)
        #expect(candidates.map { $0.url.lastPathComponent } == ["bad.png", "32.png"])
        #expect(close(candidates.map(\.score), [1, 0.5775]))
    }

    @Test func aPageWithNoFaviconLinkFallsBackToFaviconIcoOnItsOwnHost() {
        #expect(TabIcon.candidates([link("touch.png", rel: "apple-touch-icon")], page: page).map(\.url.absoluteString) == ["https://example.com:8443/favicon.ico"])
        #expect(TabIcon.candidates([], page: URL(string: "http://user:pw@localhost/a")!).map(\.url.absoluteString) == ["http://localhost/favicon.ico"])
        #expect(TabIcon.candidates([link("a.png")], page: page).map(\.url.lastPathComponent) == ["a.png"])
        #expect(TabIcon.candidates([], page: URL(string: "file:///tmp/a.html")!).isEmpty)
        #expect(TabIcon.candidates([], page: URL(string: "about:blank")!).isEmpty)
    }

    // A page hands over a data: SVG href raw, so its icon draws right only when its % escapes aren't encoded a second time.
    @Test func aRawDataSvgHrefStaysACandidate() {
        let raw = "data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16'><rect width='16' height='16' fill='%23e33'/></svg>"
        let candidates = TabIcon.candidates([TabIcon.Link(rel: "icon", href: raw)], page: page)
        #expect(candidates.map { $0.url.scheme } == ["data"])
        #expect(candidates.first?.url.absoluteString.removingPercentEncoding == raw.removingPercentEncoding)
        #expect(TabIcon.candidates([TabIcon.Link(rel: "icon", href: "data:image/svg+xml,<svg>é</svg>")], page: page).count == 1)
    }

    // A bare % and a bracket can't stand in a URL, so each is encoded while the page's own escapes stay as they are.
    @Test(arguments: [
        ("<svg width='100%'/>", "%3Csvg%20width='100%25'/%3E"),
        ("<svg id='%zz'/>", "%3Csvg%20id='%25zz'/%3E"),
        ("<svg id='a%2'/>", "%3Csvg%20id='a%252'/%3E"),
        ("<svg>[x]</svg>", "%3Csvg%3E%5Bx%5D%3C/svg%3E"),
        ("<svg fill='%23e33'/>", "%3Csvg%20fill='%23e33'/%3E"),
        ("<svg width='100%' fill='%23e33'>[é]</svg>", "%3Csvg%20width='100%25'%20fill='%23e33'%3E%5B%C3%A9%5D%3C/svg%3E"),
    ])
    func aDataHrefKeepsItsEscapesAndEncodesABarePercentOrABracket(body: String, encoded: String) {
        let url = TabIcon.candidates([TabIcon.Link(rel: "icon", href: "data:image/svg+xml," + body)], page: page).first?.url
        #expect(url?.absoluteString == "data:image/svg+xml," + encoded)
    }

    // The URL standard leaves a | in a path, and encoding an IPv6 host's brackets lost the host, so the fix-up encodes only the path's.
    @Test func anHttpHrefOnAnIpv6HostKeepsItsHost() {
        let urls = ["http://[::1]:8080/icon.png", "http://[::1]:8080/a|b%20[c].png", "https://a.test/a|b.png"].map { href in
            TabIcon.candidates([TabIcon.Link(rel: "icon", href: href)], page: page).first?.url.absoluteString
        }
        #expect(urls == ["http://[::1]:8080/icon.png", "http://[::1]:8080/a%7Cb%20%5Bc%5D.png", "https://a.test/a%7Cb.png"])
        #expect(TabIcon.candidates([TabIcon.Link(rel: "icon", href: "http://[::1]:8080/a|b.png")], page: page).first?.url.host() == "::1")
    }

    @Test func fetchingGoesOnOnlyWhileTheNextIconCouldBeatTheBestOneGot() {
        let next = { (score: Float) in TabIcon.Candidate(url: URL(string: "https://example.com/n.png")!, score: score) }
        #expect(TabIcon.keepsFetching(best: nil, next: next(0.07)))
        #expect(TabIcon.keepsFetching(best: 0.5525, next: next(0.5775)))
        #expect(!TabIcon.keepsFetching(best: 0.5775, next: next(0.5775)))
        #expect(!TabIcon.keepsFetching(best: 0.5775, next: next(0.5525)))
    }

    @Test func aDownloadScoresByTheFramesItHolds() {
        #expect(close([TabIcon.score([TabIcon.drawn])], [0.5775]))
        #expect(TabIcon.score([TabIcon.Size(16, 16), TabIcon.Size(32, 32)]) == 1)
        #expect(close([TabIcon.score([TabIcon.Size(16, 16)])], [0.5525]))
        #expect(TabIcon.score([]) == 0)
    }
}
