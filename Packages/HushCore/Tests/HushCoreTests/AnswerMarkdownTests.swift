import Testing
import HushCore

@Suite struct AnswerMarkdownTests {
    @Test func headingsListsCodeQuotesAndRulesEachBecomeABlock() {
        let answer = """
        ## Your Spaces
        You have **four** Spaces:
        - General
        - Campus

        1. Open one
        2) Pin it

        > Quoted line
        > and its next line

        ---
        ```swift
        let x = 1

        print(x)
        ```
        Done.
        """
        #expect(AnswerMarkdown.blocks(answer) == [
            .heading(level: 2, text: "Your Spaces"),
            .paragraph("You have **four** Spaces:"),
            .item(marker: "•", depth: 0, text: "General"),
            .item(marker: "•", depth: 0, text: "Campus"),
            .item(marker: "1.", depth: 0, text: "Open one"),
            .item(marker: "2.", depth: 0, text: "Pin it"),
            .quote("Quoted line\nand its next line"),
            .rule,
            .code("let x = 1\n\nprint(x)", language: "swift"),
            .paragraph("Done."),
        ])
    }

    @Test func aParagraphKeepsItsLineBreaksAndABlankLineEndsIt() {
        #expect(AnswerMarkdown.blocks("One\n  two\n\nThree") == [.paragraph("One\ntwo"), .paragraph("Three")])
    }

    // Claude nests ordered lists by 3 spaces and bullets by 2 or 4, so depth follows the indents in use.
    @Test func nestedItemsTakeTheirDepthFromTheIndentsAboveThem() {
        let answer = "1. Open\n   - a tab\n     * deeper\n   - another\n2. Close\n    - four spaces"
        #expect(AnswerMarkdown.blocks(answer) == [
            .item(marker: "1.", depth: 0, text: "Open"),
            .item(marker: "•", depth: 1, text: "a tab"),
            .item(marker: "•", depth: 2, text: "deeper"),
            .item(marker: "•", depth: 1, text: "another"),
            .item(marker: "2.", depth: 0, text: "Close"),
            .item(marker: "•", depth: 1, text: "four spaces"),
        ])
    }

    @Test func aLineUnderAnItemThatIsntAnItemCarriesOnTheItem() {
        #expect(AnswerMarkdown.blocks("- First\n  more of it\n\n  and after a gap\nNext") == [
            .item(marker: "•", depth: 0, text: "First\nmore of it\nand after a gap\nNext"),
        ])
        #expect(AnswerMarkdown.blocks("- First\n\nNew paragraph") == [
            .item(marker: "•", depth: 0, text: "First"), .paragraph("New paragraph"),
        ])
    }

    @Test func anUnclosedFenceRunsToTheEnd() {
        #expect(AnswerMarkdown.blocks("Look:\n```\nlet x = 1\n  indented") == [.paragraph("Look:"), .code("let x = 1\n  indented", language: nil)])
    }

    @Test func aFenceTakesTheFirstWordOfItsInfoAsTheLanguage() {
        #expect(AnswerMarkdown.blocks("~~~~ bash title=run\nls\n~~~~") == [.code("ls", language: "bash")])
        #expect(AnswerMarkdown.blocks("```   \nls\n```") == [.code("ls", language: nil)])
    }

    @Test func marksThatArentBlockMarksStayInTheText() {
        #expect(AnswerMarkdown.blocks("#hashtag and -dash\n*emphasis* here") == [.paragraph("#hashtag and -dash\n*emphasis* here")])
        #expect(AnswerMarkdown.blocks("# Title ##") == [.heading(level: 1, text: "Title")])
        #expect(AnswerMarkdown.blocks("* * *\n- - -") == [.rule, .rule])
    }

    @Test func emptyTextHasNoBlocks() {
        #expect(AnswerMarkdown.blocks("").isEmpty)
        #expect(AnswerMarkdown.blocks("\n  \n").isEmpty)
    }

    @Test func aPipeLineOverADelimiterRowStartsATableThatABlankLineEnds() {
        let answer = "Here:\n| Space | Tabs |\n|:------|----:|\n| General | **12** |\n| Campus | 3 |\n\nAfter"
        #expect(AnswerMarkdown.blocks(answer) == [
            .paragraph("Here:"),
            .table(header: ["Space", "Tabs"], rows: [["General", "**12**"], ["Campus", "3"]]),
            .paragraph("After"),
        ])
        #expect(AnswerMarkdown.blocks("Space | Tabs\n--- | :-:\nGeneral | 12\nplain") == [
            .table(header: ["Space", "Tabs"], rows: [["General", "12"]]), .paragraph("plain"),
        ])
    }

    @Test func aRowTakesTheHeadersCellCountAndKeepsAnEscapedPipe() {
        #expect(AnswerMarkdown.blocks("| a | b |\n|---|---|\n| 1 |\n| 1 | 2 | 3 |\n| x \\| y | z |") == [
            .table(header: ["a", "b"], rows: [["1", ""], ["1", "2"], ["x \\| y", "z"]]),
        ])
    }

    @Test func pipeLinesWithoutAMatchingDelimiterRowStayText() {
        #expect(AnswerMarkdown.blocks("| not | a table |\nnext") == [.paragraph("| not | a table |\nnext")])
        #expect(AnswerMarkdown.blocks("| a | b |\n|---|") == [.paragraph("| a | b |\n|---|")])
        #expect(AnswerMarkdown.blocks("Hello\n|---|") == [.paragraph("Hello\n|---|")])
    }

    // A table that fits keeps each column's natural width, and one that doesn't splits the room among its wide columns.
    @Test func columnsKeepTheirWidthUntilTheTableIsTooWideThenTheWideOnesShare() {
        #expect(AnswerMarkdown.columnWidths(natural: [50, 60], available: 600) == [50, 60])
        #expect(AnswerMarkdown.columnWidths(natural: [80, 400, 400], available: 600) == [80, 260, 260])
        #expect(AnswerMarkdown.columnWidths(natural: [100, 900, 300], available: 600) == [100, 250, 250])
        #expect(AnswerMarkdown.columnWidths(natural: [100, 900, 230], available: 600) == [100, 270, 230])
        #expect(AnswerMarkdown.columnWidths(natural: [], available: 600) == [])
    }

    @Test func plainTextDropsTheMarksAndKeepsTheWords() {
        #expect(ClaudeStream.plain("| Space | Tabs |\n|---|---|\n| General | **12** |") == "Space, Tabs\nGeneral, 12")
        let answer = "## Spaces\n**Four** of them, see [Hello](http://localhost/hello)\n- General\n  - `Campus`\n2. Pin\n> Quote\n---\n```\nlet x = 1\n```"
        #expect(ClaudeStream.plain(answer) == "Spaces\n\nFour of them, see Hello\n\n• General\n  • Campus\n2. Pin\n\nQuote\n\nlet x = 1")
    }
}
