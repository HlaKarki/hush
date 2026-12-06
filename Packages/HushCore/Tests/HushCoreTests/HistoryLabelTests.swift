import Testing
import HushCore

@Suite struct HistoryLabelTests {
    @Test func aRowShowsThePagesTitleElseItsAddressElseUntitled() {
        #expect(HistoryLabel.text(title: "  Second  ", url: "http://localhost/second") == "Second")
        #expect(HistoryLabel.text(title: " ", url: "http://localhost/second") == "http://localhost/second")
        #expect(HistoryLabel.text(title: nil, url: "http://localhost/second") == "http://localhost/second")
        #expect(HistoryLabel.text(title: nil, url: nil) == "Untitled")
    }

    @Test func aLabelOverSixtyCharactersIsCutWithAnEllipsis() {
        let sixty = String(repeating: "a", count: 60)
        #expect(HistoryLabel.text(title: sixty, url: nil) == sixty)
        #expect(HistoryLabel.text(title: sixty + "b", url: nil) == String(repeating: "a", count: 59) + "…")
        #expect(HistoryLabel.text(title: nil, url: "http://example.com/" + sixty).count == 60)
    }
}
