import Testing
import HushCore

@Suite struct CleanLinkTests {
    @Test func trackersGoAndEverythingElseStays() {
        #expect(CleanLink.clean("https://example.com/a/b?id=3&utm_source=news&UTM_Medium=mail&fbclid=abc&page=2#top")
            == "https://example.com/a/b?id=3&page=2#top")
        #expect(CleanLink.clean("http://127.0.0.1:8080/hello?gclid=x&q=a+b%20c&mc_eid=y") == "http://127.0.0.1:8080/hello?q=a+b%20c")
    }

    @Test func aSiteRuleReachesItsSubdomainsAndNoOtherSite() {
        #expect(CleanLink.clean("https://www.youtube.com/watch?v=dQw4&si=share1&t=42") == "https://www.youtube.com/watch?v=dQw4&t=42")
        #expect(CleanLink.clean("https://youtu.be/dQw4?si=share1") == "https://youtu.be/dQw4")
        #expect(CleanLink.clean("https://x.com/sam/status/1?s=46&t=tok&lang=en") == "https://x.com/sam/status/1?lang=en")
        #expect(CleanLink.clean("https://www.amazon.com/dp/B0?ref=a&pd_rd_w=b&pf_rd_p=c&th=1") == "https://www.amazon.com/dp/B0?th=1")
        #expect(CleanLink.clean("https://example.com/watch?v=1&si=2&t=3") == "https://example.com/watch?v=1&si=2&t=3")
        #expect(CleanLink.clean("https://notyoutube.com/?si=2") == "https://notyoutube.com/?si=2")
    }

    @Test func aURLWithNothingToStripComesBackAsItWas() {
        for url in ["https://example.com/s?q=a+b%20c&x=%2F&flag&empty=", "https://example.com/", "https://example.com/?",
                    "https://example.com/p?Q=%E2%9C%93#frag"] {
            #expect(CleanLink.clean(url) == url)
        }
    }

    @Test func onlyWebURLsAreCleaned() {
        for url in ["mailto:a@b.c?utm_source=x", "chrome://settings/?utm_source=x", "about:blank", "not a url ?utm_source=x", ""] {
            #expect(CleanLink.clean(url) == url)
        }
    }

    @Test func percentEncodedTrackerNamesAreCaughtToo() {
        #expect(CleanLink.clean("https://example.com/?utm%5Fsource=a&id=1") == "https://example.com/?id=1")
    }
}
