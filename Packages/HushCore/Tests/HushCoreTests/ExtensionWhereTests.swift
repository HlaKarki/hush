import Testing
import HushCore

@Suite struct ExtensionWhereTests {
    @Test func oneGroupSaysNothing() {
        #expect(ExtensionWhere.text([(["General", "Work"], true)]) == nil)
        #expect(ExtensionWhere.text([]) == nil)
    }

    @Test func everyGroupOnIsAllSpaces() {
        #expect(ExtensionWhere.text([(["General"], true), (["Campus", "Work"], true)]) == "All Spaces")
    }

    @Test func oneSpaceHavingItIsNamed() {
        #expect(ExtensionWhere.text([(["General"], true), (["Campus"], false)]) == "General")
    }

    @Test func otherwiseItCountsSpaces() {
        #expect(ExtensionWhere.text([(["General", "Work"], true), (["Campus"], false), (["Office"], false)]) == "2 of 4 Spaces")
        #expect(ExtensionWhere.text([(["General"], false), (["Campus"], false)]) == "0 of 2 Spaces")
    }

    @Test func aGroupWithTwoSpacesIsNotOneSpace() {
        #expect(ExtensionWhere.text([(["General", "Work"], true), (["Campus"], false)]) == "2 of 3 Spaces")
    }
}
