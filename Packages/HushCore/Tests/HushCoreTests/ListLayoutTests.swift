import CoreGraphics
import Testing
import HushCore

@Suite struct ListLayoutTests {
    static func tab(_ id: String, depth: Int = 0) -> ShelfLine { ShelfLine(id: id, kind: .tab, depth: depth, folder: nil, index: 0) }
    static func folder(_ id: String, depth: Int = 0) -> ShelfLine {
        ShelfLine(id: id, kind: .folder(name: id, collapsed: false), depth: depth, folder: nil, index: 0)
    }

    static func make(shelf: [ShelfLine] = [], open: [String] = [], splits: [[String]] = [],
                     divider: CGFloat = 0, gap: ListLayout.Gap? = nil) -> ListLayout {
        ListLayout(ListLayout.Input(shelf: shelf, open: open, splits: splits, top: 30, divider: divider, width: 240, gap: gap))
    }

    @Test func pinnedRowsStackFromTheTopThenOpenRowsThenNewTab() {
        let layout = Self.make(shelf: [Self.tab("a"), Self.tab("b")], open: ["c"], divider: 18)
        #expect(layout.rows["a"] == CGRect(x: 8, y: 30, width: 224, height: 36))
        #expect(layout.rows["b"] == CGRect(x: 8, y: 70, width: 224, height: 36))
        #expect(layout.dividerY == 110)
        #expect(layout.rows["c"] == CGRect(x: 8, y: 128, width: 224, height: 36))
        #expect(layout.newTab == CGRect(x: 8, y: 168, width: 224, height: 36))
        #expect(layout.height == 212)
        #expect(layout.order == ["a", "b", "c"])
    }

    @Test func aFolderIndentsWhatSitsInIt() {
        let layout = Self.make(shelf: [Self.folder("f"), Self.tab("a", depth: 1), Self.folder("g", depth: 1), Self.tab("b", depth: 2)])
        #expect(layout.rows["f"] == CGRect(x: 8, y: 30, width: 224, height: 36))
        #expect(layout.rows["a"] == CGRect(x: 22, y: 70, width: 210, height: 36))
        #expect(layout.rows["g"] == CGRect(x: 22, y: 110, width: 210, height: 36))
        #expect(layout.rows["b"] == CGRect(x: 36, y: 150, width: 196, height: 36))
    }

    static func closed(_ id: String) -> ShelfLine { ShelfLine(id: id, kind: .folder(name: id, collapsed: true), depth: 0, folder: nil, index: 0) }

    @Test func anOpenTopFolderGetsACardAroundItsRowsAndTheNextRowKeepsClear() {
        let layout = Self.make(shelf: [Self.tab("x"), Self.folder("f"), Self.tab("a", depth: 1), Self.tab("b", depth: 1), Self.tab("y")])
        #expect(layout.rows["f"]?.minY == 70)
        #expect(layout.rows["b"]?.minY == 150)
        #expect(layout.cards == ["f": CGRect(x: 6, y: 68, width: 228, height: 120)])
        #expect(layout.rows["y"]?.minY == 194)
    }

    @Test func aCardSitsTheSameReachOutsideItsRowsOnEverySideSoItsCornersFollowTheirs() {
        let layout = Self.make(shelf: [Self.folder("f"), Self.tab("a", depth: 1)])
        let card = layout.cards["f"]!, top = layout.rows["f"]!, last = layout.rows["a"]!
        #expect(top.minX - card.minX == ListLayout.cardReach)
        #expect(card.maxX - top.maxX == ListLayout.cardReach)
        #expect(top.minY - card.minY == ListLayout.cardReach)
        #expect(card.maxY - last.maxY == ListLayout.cardReach)
        #expect(card.maxX - last.maxX == ListLayout.cardReach)
        #expect(ListLayout.cardRadius - ListLayout.rowRadius == ListLayout.cardReach)
    }

    @Test func aFolderRowStaysPutWhenItsFolderOpens() {
        let open = Self.make(shelf: [Self.tab("x"), Self.folder("f"), Self.tab("a", depth: 1)])
        let shut = Self.make(shelf: [Self.tab("x"), Self.closed("f")])
        #expect(open.rows["f"] == shut.rows["f"])
        #expect(shut.cards.isEmpty)
    }

    @Test func aClosedFolderThatShowsItsShownTabGetsNoCard() {
        let layout = Self.make(shelf: [Self.closed("f"), Self.tab("a", depth: 1), Self.tab("y")])
        #expect(layout.cards.isEmpty)
        #expect(layout.rows["y"]?.minY == 110)
    }

    @Test func aSubfolderSharesItsTopFoldersCard() {
        let layout = Self.make(shelf: [Self.folder("f"), Self.tab("a", depth: 1), Self.folder("g", depth: 1), Self.tab("b", depth: 2)])
        #expect(layout.cards == ["f": CGRect(x: 6, y: 28, width: 228, height: 160)])
    }

    @Test func anOpenFolderWithNothingInItGetsACardAroundItsRow() {
        let layout = Self.make(shelf: [Self.folder("f"), Self.tab("y")])
        #expect(layout.cards == ["f": CGRect(x: 6, y: 28, width: 228, height: 40)])
        #expect(layout.rows["y"]?.minY == 74)
    }

    @Test func twoOpenFoldersInARowKeepAGapBetweenTheirCards() {
        let layout = Self.make(shelf: [Self.folder("f"), Self.tab("a", depth: 1), Self.folder("g"), Self.tab("b", depth: 1)], divider: 18)
        #expect(layout.cards["f"] == CGRect(x: 6, y: 28, width: 228, height: 80))
        #expect(layout.cards["g"] == CGRect(x: 6, y: 112, width: 228, height: 80))
        #expect(layout.dividerY == 198)
    }

    @Test func aGapInsideAFolderGrowsItsCardAndOneAfterItStaysOutside() {
        let shelf = [Self.folder("f"), Self.tab("a", depth: 1), Self.tab("y")]
        let inside = Self.make(shelf: shelf, gap: .before("a"))
        #expect(inside.cards["f"] == CGRect(x: 6, y: 28, width: 228, height: 120))
        let after = Self.make(shelf: shelf, gap: .before("y"))
        #expect(after.cards["f"] == CGRect(x: 6, y: 28, width: 228, height: 80))
        #expect(after.rows["y"]?.minY == 154)
        #expect(Self.make(shelf: [Self.folder("f"), Self.tab("a", depth: 1)], gap: .pinnedEnd).cards["f"]?.height == 80)
    }

    @Test func aSplitSharesOneRowAsCellsOverABackdrop() {
        let layout = Self.make(open: ["a", "b", "c"], splits: [["a", "b"]])
        #expect(layout.backdrops["a"] == CGRect(x: 8, y: 30, width: 224, height: 36))
        #expect(layout.rows["a"] == CGRect(x: 8, y: 30, width: 111, height: 36))
        #expect(layout.rows["b"] == CGRect(x: 121, y: 30, width: 111, height: 36))
        #expect(layout.rows["c"]?.minY == 70)
        #expect(layout.order == ["a", "b", "c"])
    }

    @Test func aSplitWhoseTabsAreApartGetsNoSharedRow() {
        let layout = Self.make(open: ["a", "c", "b"], splits: [["a", "b"]])
        #expect(layout.backdrops.isEmpty)
        #expect(layout.rows["a"]?.width == 224)
        #expect(layout.rows["b"]?.minY == 110)
    }

    @Test func eachGapOpensOneRowOfRoom() {
        let shelf = [Self.tab("a"), Self.tab("b")]
        #expect(Self.make(shelf: shelf, gap: .before("b")).rows["b"]?.minY == 110)
        #expect(Self.make(shelf: shelf, gap: .before("a")).rows["a"]?.minY == 70)
        #expect(Self.make(shelf: shelf, gap: .pinnedEnd).newTab.minY == 150)
        let open = Self.make(open: ["c", "d"], gap: .open(1))
        #expect(open.rows["c"]?.minY == 30)
        #expect(open.rows["d"]?.minY == 110)
        #expect(open.newTab.minY == 150)
        #expect(Self.make(open: ["c", "d"]).newTab.minY == 110)
        #expect(Self.make(open: ["c", "d"], gap: .open(2)).newTab.minY == 150)
        #expect(Self.make().newTab.minY == 30)
        #expect(Self.make(open: ["c", "d"], gap: .open(2)).height == Self.make(open: ["c", "d"]).height + 40)
    }

    @Test func anOpenGapCountsTabsNotSplitRows() {
        let layout = Self.make(open: ["a", "b", "c"], splits: [["a", "b"]], gap: .open(2))
        #expect(layout.rows["c"]?.minY == 110)
    }

    @Test func aRangeListsTheRowsItTouchesInListOrder() {
        let layout = Self.make(shelf: (0..<10).map { Self.tab("p\($0)") }, open: ["o0", "o1"], splits: [["o0", "o1"]])
        #expect(layout.ids(in: 0...29) == [])
        #expect(layout.ids(in: 0...30) == ["p0"])
        #expect(layout.ids(in: 66...70) == ["p0", "p1"])
        #expect(layout.ids(in: 106.5...107) == [])
        #expect(layout.ids(in: 387...2000) == ["p9", "o0", "o1"])
        #expect(layout.ids(in: 386...386) == ["p8"])
        #expect(layout.ids(in: 3000...4000) == [])
    }

    @Test func firstRunBisectsToTheFirstTopTheYFallsBefore() {
        let tops: [CGFloat] = [30, 70, 110, 150]
        let half: (Int) -> CGFloat = { _ in 20 }
        #expect(ListLayout.firstRun(tops: tops, before: 10, reach: half) == 0)
        #expect(ListLayout.firstRun(tops: tops, before: 49, reach: half) == 0)
        #expect(ListLayout.firstRun(tops: tops, before: 50, reach: half) == 1)
        #expect(ListLayout.firstRun(tops: tops, before: 169, reach: half) == 3)
        #expect(ListLayout.firstRun(tops: tops, before: 170, reach: half) == nil)
        #expect(ListLayout.firstRun(tops: [], before: 0, reach: half) == nil)
        #expect(ListLayout.firstRun(tops: tops, before: 95, reach: { $0 == 1 ? 30 : 10 }) == 1)
    }
}
