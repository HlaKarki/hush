import Testing
@testable import HushCore

@Suite struct HTMLTests {
    @Test func escapesTheFourMarkupCharacters() {
        #expect(HTML.escape("<a href=\"x\">Tom & Jerry</a>") == "&lt;a href=&quot;x&quot;&gt;Tom &amp; Jerry&lt;/a&gt;")
    }

    @Test func anAmpersandIsEscapedOnceNotTwice() {
        #expect(HTML.escape("&lt;") == "&amp;lt;")
    }

    @Test func plainTextAndEmptyStayAsTheyAre() {
        #expect(HTML.escape("history, 12 pages") == "history, 12 pages")
        #expect(HTML.escape("") == "")
    }
}
