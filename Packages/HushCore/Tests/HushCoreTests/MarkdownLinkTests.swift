import Testing
import HushCore

@Suite struct MarkdownLinkTests {
    @Test func aLinkPutsTheTitleInBracketsAndTheAddressInParentheses() {
        #expect(MarkdownLink.text(title: "  Hello  ", url: "http://localhost/hello") == "[Hello](http://localhost/hello)")
    }

    @Test func aPageWithNoTitleUsesItsAddressAsTheText() {
        #expect(MarkdownLink.text(title: nil, url: "http://localhost/a") == "[http://localhost/a](http://localhost/a)")
        #expect(MarkdownLink.text(title: " ", url: "http://localhost/a") == "[http://localhost/a](http://localhost/a)")
    }

    @Test func bracketsInTheTitleAndParenthesesInTheAddressKeepTheLinkWhole() {
        #expect(MarkdownLink.text(title: "[draft] a\\b", url: "https://en.wikipedia.org/wiki/Arc_(browser)")
            == "[\\[draft\\] a\\\\b](https://en.wikipedia.org/wiki/Arc_%28browser%29)")
    }
}
