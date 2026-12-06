import Foundation
import Testing
import HushCore

private func widths(_ natural: [CGFloat], room: CGFloat) -> [CGFloat] {
    ChipLayout.widths(natural: natural, room: room, gap: 4, least: 26, titled: 56, most: 150)
}

@Suite struct ChipLayoutTests {
    @Test func chipsThatFitKeepTheirOwnWidthUpToTheMost() {
        #expect(widths([80, 60], room: 300) == [80, 60])
        #expect(widths([400], room: 300) == [150])
        #expect(widths([], room: 300) == [])
    }

    @Test func theWidestChipsShrinkFirst() {
        #expect(widths([150, 40, 150], room: 264) == [108, 40, 108])
        #expect(widths([100, 100, 100, 100], room: 252) == [60, 60, 60, 60])
    }

    @Test func aChipWithNoRoomForATitleShowsItsIconAlone() {
        #expect(widths([100, 100, 100, 100], room: 212) == [26, 26, 26, 26])
        #expect(widths([40, 100, 100, 100, 100, 100, 100, 100], room: 300) == [26, 26, 26, 26, 26, 26, 26, 26])
        #expect(widths([30, 120, 120, 120, 120], room: 230) == [30, 26, 26, 26, 26])
    }
}
