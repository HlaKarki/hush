import Foundation
import Testing
@testable import HushCore

@Suite struct URLPartsTests {
    @Test func theFragmentIsCutAtTheFirstHash() {
        #expect(URL(string: "https://a.test/p?q=1#top#x")!.withoutFragment == "https://a.test/p?q=1")
        #expect(URL(string: "https://a.test/p#")!.withoutFragment == "https://a.test/p")
    }

    @Test func anAddressWithNoFragmentIsUnchanged() {
        #expect(URL(string: "https://a.test/p?q=1")!.withoutFragment == "https://a.test/p?q=1")
    }

    @Test func theSiteNamesTheHostAndAWrittenPort() {
        #expect(URL(string: "https://a.test/p")!.site == "a.test")
        #expect(URL(string: "http://a.test:8080/p")!.site == "a.test:8080")
        #expect(URL(string: "https://a.test:443/p")!.site == "a.test:443")
    }

    @Test func anAddressWithNoHostHasNoSite() {
        #expect(URL(string: "about:blank")!.site == nil)
    }
}
