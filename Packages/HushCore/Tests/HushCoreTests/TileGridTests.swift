import CoreGraphics
import Testing
import HushCore

@Suite struct TileGridTests {
    @Test func noTilesTakeNoHeight() {
        let grid = TileGrid(count: 0, width: 240)
        #expect(grid.height == 0)
        #expect(grid.frames.isEmpty)
        #expect(grid.index(at: CGPoint(x: 100, y: 20)) == 0)
    }

    @Test func oneTileFillsTheLine() {
        let grid = TileGrid(count: 1, width: 240)
        #expect(grid.frames == [CGRect(x: 8, y: 4, width: 224, height: 44)])
        #expect(grid.height == 54)
    }

    @Test func fourTilesShareOneLine() {
        let grid = TileGrid(count: 4, width: 240)
        #expect(grid.frames.map(\.minX) == [8, 65.5, 123, 180.5])
        #expect(grid.frames.allSatisfy { $0.width == 51.5 && $0.minY == 4 })
        #expect(grid.height == 54)
    }

    @Test func aFifthTileStartsASecondLineAtTheSameWidth() {
        let grid = TileGrid(count: 5, width: 240)
        #expect(grid.frames[4] == CGRect(x: 8, y: 54, width: 51.5, height: 44))
        #expect(grid.height == 104)
    }

    @Test func thePointPicksTheTileUnderItAndClampsOutside() {
        let two = TileGrid(count: 2, width: 240)
        #expect(two.index(at: CGPoint(x: 30, y: 20)) == 0)
        #expect(two.index(at: CGPoint(x: 200, y: 20)) == 1)
        #expect(two.index(at: CGPoint(x: -50, y: -10)) == 0)
        #expect(two.index(at: CGPoint(x: 500, y: 20)) == 1)
        let five = TileGrid(count: 5, width: 240)
        #expect(five.index(at: CGPoint(x: 30, y: 70)) == 4)
        // The second line has one tile, so a point to its right still lands on the last one.
        #expect(five.index(at: CGPoint(x: 200, y: 70)) == 4)
        #expect(five.index(at: CGPoint(x: 200, y: 300)) == 4)
    }
}
