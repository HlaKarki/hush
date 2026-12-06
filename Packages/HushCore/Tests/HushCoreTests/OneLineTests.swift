import Testing
import HushCore

@Suite struct OneLineTests {
    @Test func pastedLinesJoinWithOneSpaceEach() {
        #expect(OneLine.join("https://a.example/\nhttps://b.example/x\r\nhttps://c.example/") == "https://a.example/ https://b.example/x https://c.example/")
        #expect(OneLine.join("tea  \n\n\t milk") == "tea milk")
    }

    @Test func lineBreaksAtTheEndsGoAway() {
        #expect(OneLine.join("\n  tea\n") == "tea")
        #expect(OneLine.join("\n\n") == "")
    }

    @Test func textOnOneLineStaysAsTyped() {
        #expect(OneLine.join("tea  and milk ") == "tea  and milk ")
        #expect(OneLine.join("") == "")
    }

    @Test func theCaretKeepsItsPlaceInTheJoinedText() {
        #expect(OneLine.caret(4, in: "tea\nmilk") == 4)
        #expect(OneLine.caret(7, in: "\n\ntea\n\nmilk") == 4)
        #expect(OneLine.caret(9, in: "tea\nmilk\n") == 8)
        #expect(OneLine.caret(2, in: "tea") == 2)
    }
}
