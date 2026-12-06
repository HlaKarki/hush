import Foundation
import Testing
import HushCore

@Suite struct SiteTests {
    private func differs(_ from: String, _ to: String) -> Bool {
        Site.differs(URL(string: from), URL(string: to))
    }

    @Test func subdomainsShareASiteAndOtherDomainsDont() {
        #expect(!differs("https://campus.instructure.com/courses", "https://campus.instructure.com/grades"))
        #expect(!differs("https://mail.google.com/", "https://docs.google.com/d/1"))
        #expect(!differs("https://www.github.com/", "https://GitHub.com/Octocat"))
        #expect(!differs("http://example.com/", "https://example.com/"))
        #expect(differs("https://campus.instructure.com/", "https://www.example.edu/"))
        #expect(differs("https://github.com/", "https://gitlab.com/"))
    }

    @Test func countryCodeSuffixesKeepThreeLabels() {
        #expect(!differs("https://news.bbc.co.uk/", "https://www.bbc.co.uk/sport"))
        #expect(differs("https://bbc.co.uk/", "https://itv.co.uk/"))
        #expect(differs("https://shop.example.com.au/", "https://other.com.au/"))
        #expect(!differs("https://a.example.de/", "https://b.example.de/"))
    }

    @Test func addressesAndBareHostsAreTheirOwnSiteAndPortsDontCount() {
        #expect(differs("http://127.0.0.1:5000/peek", "http://localhost:5000/second"))
        #expect(!differs("http://127.0.0.1:5000/", "http://127.0.0.1:6000/"))
        #expect(!differs("http://localhost:5000/", "http://localhost/other"))
        #expect(differs("http://10.0.0.1/", "http://10.0.0.2/"))
        #expect(differs("http://[::1]:5000/", "http://localhost:5000/"))
    }

    @Test func onlyWebTargetsFromWebPagesCount() {
        #expect(!differs("https://github.com/", "mailto:sam@example.com"))
        #expect(!differs("https://github.com/", "zoommtg://zoom.us/join"))
        #expect(!differs("chrome://history/", "https://github.com/"))
        #expect(!differs("https://github.com/", "about:blank"))
        #expect(!Site.differs(nil, URL(string: "https://github.com/")))
        #expect(!Site.differs(URL(string: "https://github.com/"), nil))
    }

    @Test func sameNeedsTwoWebPagesOnOneSite() {
        let same = { (a: String?, b: String?) in Site.same(a.flatMap(URL.init(string:)), b.flatMap(URL.init(string:))) }
        #expect(same("https://mail.google.com/", "https://docs.google.com/d/1"))
        #expect(same("http://localhost:5000/a", "http://localhost:6000/b"))
        #expect(!same("http://icona.test:5000/", "http://iconb.test:5000/"))
        #expect(!same("https://github.com/", "about:blank"))
        #expect(!same("about:blank", "about:blank"))
        #expect(!same(nil, "https://github.com/"))
        #expect(!same("https://github.com/", nil))
    }
}
