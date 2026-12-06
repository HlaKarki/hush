import Testing
import HushCore

@Suite struct HistoryContentsTests {
    @Test(arguments: [
        ("https://garden.test/plans", "plan", "garden.test/plans"),
        ("http://teapot.test/", "teapot", "teapot.test"),
        ("http://teapot.test", "teapot", "teapot.test"),
        ("https://teapot.test/?q=1", "teapot", "teapot.test/?q=1"),
        ("https://teapot.test/#top", "teapot", "teapot.test/#top"),
        ("http://127.0.0.1:8080/second", "second", "127.0.0.1:8080/second"),
        ("https://me:pw@example.com/a", "exam", "example.com/a"),
        ("https://ftp.example.com/a", "exam", "https://ftp.example.com/a"),
    ])
    func theSchemeAndABareSlashGoWhileAnFtpHostKeepsItsScheme(url: String, typed: String, shown: String) {
        #expect(HistoryContents.shown(url, typed: typed) == shown)
    }

    @Test(arguments: [
        ("https://gard", "https://garden.test/plans"),
        ("HTTPS://GARD", "https://garden.test/plans"),
        ("ht", "https://garden.test/plans"),
        ("plans ht", "https://garden.test/plans"),
        ("tps", "garden.test/plans"),
    ])
    func aTypedSchemeOrAWordThatStartsTheAddressKeepsTheScheme(typed: String, shown: String) {
        #expect(HistoryContents.shown("https://garden.test/plans", typed: typed) == shown)
    }

    @Test(arguments: [
        ("https://www.kettle.test/whistle", "kettle", "kettle.test/whistle"),
        ("https://www.kettle.test/whistle", "www.kett", "www.kettle.test/whistle"),
        ("https://www.kettle.test/whistle", "ww", "www.kettle.test/whistle"),
        ("https://www.kettle.test/whistle", "w.ke", "www.kettle.test/whistle"),
        ("https://www.kettle.test/whistle", "whistle", "kettle.test/whistle"),
        ("https://www.kettle.co.uk/", "kettle", "kettle.co.uk"),
        ("https://www.github.io/x", "git", "www.github.io/x"),
        ("https://www.co.uk/x", "co", "www.co.uk/x"),
        ("http://www.localhost/x", "local", "www.localhost/x"),
        ("https://www2.kettle.test/x", "kettle", "www2.kettle.test/x"),
    ])
    func wwwGoesOnlyBeforeARegistrableDomainAndStaysWhenAWordMatchesInIt(url: String, typed: String, shown: String) {
        #expect(HistoryContents.shown(url, typed: typed) == shown)
    }

    @Test(arguments: [
        ("https://a.test/a%20b", "a b"),
        ("https://a.test/%3Cb%3E%22%7E%5F%2D", "<b>\"~_-"),
        ("https://a.test/%2F%25%3F%23%26%2B%2E%3A", "%2F%25%3F%23%26%2B%2E%3A"),
        ("https://a.test/caf%C3%A9", "café"),
        ("https://a.test/a%E2%80%AEb", "a%E2%80%AEb"),
        ("https://a.test/a%C2%A0b", "a%C2%A0b"),
        ("https://a.test/a%0Ab", "a%0Ab"),
        ("https://a.test/a%20b%FF?x=%20#y%20", "a%20b%FF?x= #y "),
        ("https://a.test/a%C3", "a%C3"),
        ("https://a.test/a+b", "a+b"),
    ])
    func thePathQueryAndFragmentDecodeOnlyWhatChromiumShows(url: String, rest: String) {
        #expect(HistoryContents.shown(url, typed: "zzz") == "a.test/" + rest)
    }

    // A Unicode host needs Chromium's spoof checks, so an IDN host keeps the punycode WebKit stores.
    @Test(arguments: [
        ("https://xn--mnchen-3ya.de/karte", "xn--mnchen-3ya.de/karte"),
        ("https://www.xn--mnchen-3ya.de/", "xn--mnchen-3ya.de"),
        ("https://münchen.de/", "xn--mnchen-3ya.de"),
        ("http://[::1]:8080/a", "[::1]:8080/a"),
        ("http://[2001:db8::1]/", "[2001:db8::1]"),
        ("https://a.test:443/a", "a.test/a"),
        ("http://a.test:80/", "a.test"),
        ("https://a.test:80/a", "a.test:80/a"),
    ])
    func anIdnAnIpv6OrAPortedHostShowsAsChromiumFormatsIt(url: String, shown: String) {
        #expect(HistoryContents.shown(url, typed: "zzz") == shown)
    }

    @Test func anAddressItCantParseShowsAsStored() {
        #expect(HistoryContents.shown("about:blank", typed: "blank") == "about:blank")
        #expect(HistoryContents.shown("not a url", typed: "not") == "not a url")
    }
}
