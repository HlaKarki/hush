import Foundation
import Testing
import HushCore

@Suite struct FrameSiteTests {
    private func line(_ page: String?, _ frame: String?) -> String? {
        FrameSite.line(page: page.flatMap(URL.init(string:)), frame: frame.flatMap(URL.init(string:)))
    }

    @Test func noFrameOrTheSameSiteHasNoLine() {
        #expect(line("https://shop.example.com/cart", nil) == nil)
        #expect(line("https://shop.example.com/cart", "https://pay.example.com") == nil)
        #expect(line("https://www.bbc.co.uk/", "https://news.bbc.co.uk") == nil)
        #expect(line("http://localhost:5000/checkout", "http://localhost:6000") == nil)
    }

    @Test func anotherSiteNamesTheFramesHost() {
        #expect(line("https://shop.example.com/cart", "https://checkout.stripe.com") == "In a frame from checkout.stripe.com")
        #expect(line("http://127.0.0.1:5000/checkout", "http://pay.test:5000") == "In a frame from pay.test")
        #expect(line("http://localhost:5000/", "http://127.0.0.1:5000") == "In a frame from 127.0.0.1")
    }

    @Test func privateSuffixesSplitSites() {
        #expect(line("https://bank.dyndns.org/", "https://evil.dyndns.org") == "In a frame from evil.dyndns.org")
        #expect(line("https://a.github.io/", "https://b.github.io") == "In a frame from b.github.io")
        #expect(line("https://a.github.io/pay", "https://a.github.io") == nil)
    }

    @Test func aBlobFrameIsItsInnerOrigin() {
        #expect(line("https://shop.example.com/", "blob:https://pay.example.com/5d2a") == nil)
        #expect(line("https://shop.example.com/", "blob:https://evil.dyndns.org/5d2a") == "In a frame from evil.dyndns.org")
    }

    @Test func anOpaqueFrameOnAWebPageIsAnotherSite() {
        #expect(line("https://shop.example.com/", "data:") == "In a frame from another site")
        #expect(line("https://shop.example.com/", "data:text/html,pay") == "In a frame from another site")
        #expect(line("https://shop.example.com/", "null") == "In a frame from another site")
        #expect(line("about:blank", "data:") == nil)
    }

    @Test func aWebKitOriginNoURLHoldsIsAnotherSite() {
        #expect(FrameSite.origin(protocol: "http", host: "pay.test", port: 5000, scheme: "http") == URL(string: "http://pay.test:5000"))
        #expect(FrameSite.origin(protocol: "https", host: "pay.example.com", port: 0, scheme: "https") == URL(string: "https://pay.example.com"))
        #expect(FrameSite.origin(protocol: "", host: "", port: 0, scheme: "data") == URL(string: "data:"))
        // WebKit gives an IPv6 host without its brackets, which no URL parses.
        let bare = FrameSite.origin(protocol: "http", host: "::1", port: 5000, scheme: "http")
        #expect(bare == URL(string: "null"))
        #expect(FrameSite.line(page: URL(string: "http://[::1]:5000/checkout"), frame: bare) == "In a frame from another site")
    }

    @Test func aWebFrameOnAPageOffTheWebIsNamed() {
        #expect(line("about:blank", "https://pay.example.com") == "In a frame from pay.example.com")
        #expect(line(nil, "https://pay.example.com") == "In a frame from pay.example.com")
    }
}
