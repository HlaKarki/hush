import CoreGraphics
import Testing
import HushCore

@Suite struct SpaceBarLayoutTests {
    @Test func theDownloadsButtonKeepsTheLeftEndAtEveryWidth() {
        let slot = CGRect(x: 8, y: 7, width: 26, height: 26)
        #expect(SpaceBarLayout(count: 1, width: 400, height: 40).downloads == slot)
        #expect(SpaceBarLayout(count: 4, width: 240, height: 40).downloads == slot)
        #expect(SpaceBarLayout(count: 9, width: 180, height: 40).downloads == slot)
    }

    @Test func fourSpacesClearTheButtonAndStayCenteredInTheSidebar() {
        let bar = SpaceBarLayout(count: 4, width: 240, height: 40)
        #expect(bar.frames == [53, 89, 125, 161].map { CGRect(x: $0, y: 7, width: 26, height: 26) })
    }

    @Test func fiveSpacesWouldReachTheButtonSoTheyCenterInTheRoomBesideIt() {
        let bar = SpaceBarLayout(count: 5, width: 240, height: 40)
        #expect(bar.frames == [53, 89, 125, 161, 197].map { CGRect(x: $0, y: 7, width: 26, height: 26) })
    }

    @Test func sixSpacesShrinkTheGap() {
        let bar = SpaceBarLayout(count: 6, width: 240, height: 40)
        let lefts: [CGFloat] = [44, 76.4, 108.8, 141.2, 173.6, 206]
        #expect(zip(bar.frames, lefts).allSatisfy { abs($0.minX - $1) < 0.001 })
        #expect(bar.frames.allSatisfy { $0.width == 26 })
    }

    @Test func nineSpacesInTheNarrowestSidebarShrinkTheButtons() {
        let bar = SpaceBarLayout(count: 9, width: 180, height: 40)
        #expect(bar.frames.first?.minX == 44)
        #expect(abs((bar.frames.last?.maxX ?? 0) - 172) < 0.001)
        #expect(zip(bar.frames, bar.frames.dropFirst()).allSatisfy { abs($1.minX - $0.maxX - 4) < 0.001 })
        #expect(bar.frames.allSatisfy { abs($0.width - 96.0 / 9) < 0.001 && $0.height == $0.width && abs($0.midY - 20) < 0.001 })
    }

    @Test func oneSpaceSitsInTheMiddle() {
        #expect(SpaceBarLayout(count: 1, width: 240, height: 40).frames == [CGRect(x: 107, y: 7, width: 26, height: 26)])
    }
}
