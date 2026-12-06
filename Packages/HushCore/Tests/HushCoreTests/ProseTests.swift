import Testing
@testable import HushCore

struct ProseTests {
    @Test func joinsNamesWithAndAndNoSerialComma() {
        #expect(Prose.and([]) == "")
        #expect(Prose.and(["General"]) == "General")
        #expect(Prose.and(["General", "Seven"]) == "General and Seven")
        #expect(Prose.and(["General", "Seven", "Eight"]) == "General, Seven and Eight")
    }
}
