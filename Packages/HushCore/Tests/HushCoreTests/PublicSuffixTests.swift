import Testing
import HushCore

@Suite struct PublicSuffixTests {
    let list = PublicSuffixList(text: "// comment\ncom\nuk\nco.uk\n*.ck\n!www.ck\n\n// ===BEGIN PRIVATE DOMAINS===\ngithub.io\n")

    @Test func aSiteIsOneLabelAboveItsSuffix() {
        #expect(list.registrableDomain("www.example.com") == "example.com")
        #expect(list.registrableDomain("example.com") == "example.com")
        #expect(list.registrableDomain("news.bbc.co.uk") == "bbc.co.uk")
    }

    @Test func aSuffixOnItsOwnHasNoSite() {
        #expect(list.registrableDomain("com") == nil)
        #expect(list.registrableDomain("co.uk") == nil)
        #expect(list.registrableDomain("c.ck") == nil)
    }

    @Test func wildcardsAndExceptionsFollowTheListRules() {
        #expect(list.registrableDomain("a.b.c.ck") == "b.c.ck")
        #expect(list.registrableDomain("www.ck") == "www.ck")
        #expect(list.registrableDomain("x.www.ck") == "www.ck")
    }

    @Test func privateSuffixesSplitSitesTheWayChromiumDoes() {
        #expect(list.registrableDomain("x.a.github.io") == "a.github.io")
        #expect(list.registrableDomain("b.github.io") == "b.github.io")
    }

    @Test func anUnlistedNameEndsInItsLastLabel() {
        #expect(list.registrableDomain("ads.localhost") == "ads.localhost")
        #expect(list.registrableDomain("localhost") == nil)
    }

    @Test func caseAndATrailingDotDontMatter() {
        #expect(list.registrableDomain("WWW.Example.COM.") == "example.com")
    }

    @Test func addressesHaveNoSite() {
        #expect(list.registrableDomain("127.0.0.1") == nil)
        #expect(list.registrableDomain("::1") == nil)
        #expect(list.registrableDomain("[::1]") == nil)
    }

    @Test func theBundledListKnowsRealSuffixes() {
        #expect(PublicSuffixList.shared.registrableDomain("news.bbc.co.uk") == "bbc.co.uk")
        #expect(PublicSuffixList.shared.registrableDomain("sam.github.io") == "sam.github.io")
    }
}
