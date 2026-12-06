import Testing
@testable import HushCore

struct ClaudeDoingTests {
    @Test func executeShowsItsDoingOrAPlainLine() {
        #expect(ClaudeDoing.next(nil, tool: "execute", doing: "Filling in the shipping form") == "Filling in the shipping form")
        #expect(ClaudeDoing.next("Reading the page", tool: "execute", doing: nil) == "Working in the page")
        #expect(ClaudeDoing.next("Adding milk", tool: "execute", doing: "  \n ") == "Working in the page")
    }

    @Test func aReadNamesItselfOnlyWhenNoLineShowsYet() {
        #expect(ClaudeDoing.next(nil, tool: "snapshot", doing: nil) == "Reading the page")
        #expect(ClaudeDoing.next(nil, tool: "screenshot", doing: nil) == "Looking at the page")
        #expect(ClaudeDoing.next("Adding milk", tool: "snapshot", doing: nil) == "Adding milk")
        #expect(ClaudeDoing.next("Adding milk", tool: "screenshot", doing: "ignored") == "Adding milk")
        #expect(ClaudeDoing.next("Adding milk", tool: "events", doing: nil) == "Adding milk")
        #expect(ClaudeDoing.next(nil, tool: "events", doing: nil) == nil)
    }

    @Test func theLineIsTheFirstLineWithoutItsStopCutTo60() {
        #expect(ClaudeDoing.next(nil, tool: "execute", doing: "  Adding milk.\nThen sending it") == "Adding milk")
        let long = ClaudeDoing.next(nil, tool: "execute", doing: String(repeating: "a", count: 80))
        #expect(long == String(repeating: "a", count: 59) + "…")
        #expect(ClaudeDoing.next(nil, tool: "execute", doing: String(repeating: "b", count: 60)) == String(repeating: "b", count: 60))
    }
}
