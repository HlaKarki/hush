import CoreGraphics
import Testing
import HushCore

@Suite struct SwitcherLayoutTests {
    @Test func fiveFullTilesCenterOnTheCard() {
        let layout = SwitcherLayout.fit(count: 5, cardX: 240, cardWidth: 1000, window: 1240)
        #expect(layout.tile == CGSize(width: 164, height: 142))
        #expect(layout.thumbnail == CGSize(width: 144, height: 96))
        #expect(layout.width == 844)
        #expect(layout.height == 166)
        #expect(layout.x == 318)
        #expect(layout.tileFrames(5).map(\.minX) == [12, 176, 340, 504, 668])
        #expect(layout.tileFrames(5).allSatisfy { $0.minY == 12 && $0.size == layout.tile })
    }

    @Test func twoTilesMakeANarrowPanel() {
        let layout = SwitcherLayout.fit(count: 2, cardX: 240, cardWidth: 1000, window: 1240)
        #expect(layout.tile.width == 164)
        #expect(layout.width == 352)
        #expect(layout.x == 564)
    }

    @Test func aNarrowCardOnTheRightKeepsThePanelInsideTheWindow() {
        let layout = SwitcherLayout.fit(count: 5, cardX: 600, cardWidth: 380, window: 1000)
        #expect(layout.width == 844)
        #expect(layout.x == 140)
    }

    @Test func aNarrowCardOnTheLeftKeepsThePanelInsideTheWindow() {
        let layout = SwitcherLayout.fit(count: 5, cardX: 0, cardWidth: 600, window: 960)
        #expect(layout.width == 844)
        #expect(layout.x == 16)
    }

    @Test func aNarrowWindowShrinksTheTilesAndKeepsThreeToTwo() {
        let layout = SwitcherLayout.fit(count: 5, cardX: 180, cardWidth: 460, window: 640)
        #expect(layout.tile == CGSize(width: 116, height: 110))
        #expect(layout.thumbnail == CGSize(width: 96, height: 64))
        #expect(layout.width == 604)
        #expect(layout.x == 20)
    }

    @Test func theThumbnailSitsInsideItsTile() {
        let layout = SwitcherLayout.fit(count: 3, cardX: 240, cardWidth: 1000, window: 1240)
        #expect(layout.thumbnailFrame == CGRect(x: 10, y: 10, width: 144, height: 96))
        #expect(layout.labelFrame == CGRect(x: 10, y: 114, width: 144, height: 18))
    }
}
