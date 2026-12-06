import Testing
import HushCore

@Suite struct PageMenuItemsTests {
    @Test func separatorsNeverLeadTrailOrSitTogether() {
        #expect(PageMenuItems.keep(separators: [true, true, false, true, true, true, false, true]) == [2, 3, 6])
    }

    @Test func aMenuWithNothingToDropKeepsEveryItem() {
        #expect(PageMenuItems.keep(separators: [false, false, false, true, false, false, true, false]) == Array(0..<8))
    }
}
