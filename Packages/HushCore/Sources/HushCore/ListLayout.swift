import CoreGraphics

// Where every row of the tab list sits, worked out without a view, so the list only makes views for the rows near the visible part.
// Frames are in list points from the top left, like TileGrid.
public struct ListLayout: Equatable, Sendable {
    public static let rowHeight: CGFloat = 36
    public static let rowGap: CGFloat = 4
    public static let rowRadius: CGFloat = 10
    // A card sits this far outside its rows on every side, so its corners stay concentric with a row's.
    public static let cardReach: CGFloat = 2
    public static let cardRadius = rowRadius + cardReach
    static let step = rowHeight + rowGap

    // Where a dragged row opens a slot, as the drop target names it.
    public enum Gap: Equatable, Sendable {
        case before(String)
        case pinnedEnd
        case open(Int)
    }

    public struct Input: Sendable {
        public var shelf: [ShelfLine]
        public var open: [String]
        public var splits: [[String]]
        public var top: CGFloat
        public var divider: CGFloat
        public var width: CGFloat
        public var gap: Gap?

        public init(shelf: [ShelfLine], open: [String], splits: [[String]], top: CGFloat, divider: CGFloat, width: CGFloat, gap: Gap?) {
            self.shelf = shelf
            self.open = open
            self.splits = splits
            self.top = top
            self.divider = divider
            self.width = width
            self.gap = gap
        }
    }

    public private(set) var rows: [String: CGRect] = [:]
    public private(set) var backdrops: [String: CGRect] = [:]
    // The card behind each open top folder and everything in it, by the folder's id.
    public private(set) var cards: [String: CGRect] = [:]
    public private(set) var order: [String] = []
    public private(set) var dividerY: CGFloat = 0
    public private(set) var newTab: CGRect = .zero
    public private(set) var height: CGFloat = 0
    // Each row's top and ids in list order, which only grow downward, so a range finds its rows by bisection.
    private var units: [(top: CGFloat, ids: [String])] = []

    public init(_ input: Input) {
        let width = input.width
        var y = input.top
        func put(_ ids: [String], depth: Int) {
            let indent = CGFloat(depth) * 14
            let frame = CGRect(x: 8 + indent, y: y, width: width - 16 - indent, height: Self.rowHeight)
            if ids.count > 1 { backdrops[ids[0]] = frame }
            let cell = (frame.width - 2 * CGFloat(ids.count - 1)) / CGFloat(ids.count)
            for (offset, id) in ids.enumerated() {
                rows[id] = CGRect(x: frame.minX + CGFloat(offset) * (cell + 2), y: y, width: cell, height: frame.height)
            }
            units.append((y, ids))
            order += ids
            y += Self.step
        }
        var card: (id: String, top: CGFloat)?
        // The next card reaches up above its row, so the row after a card starts a gap plus that reach under it.
        func closeCard() {
            guard let open = card else { return }
            cards[open.id] = CGRect(x: 8 - Self.cardReach, y: open.top, width: width - 16 + 2 * Self.cardReach, height: y - Self.rowGap + Self.cardReach - open.top)
            card = nil
            y += Self.rowGap
        }
        for (index, run) in Self.runs(input.shelf.map(\.id), kinds: input.shelf.map(\.kind), splits: input.splits) {
            let line = input.shelf[index]
            if line.depth == 0 { closeCard() }
            if input.gap == .before(run[0]) { y += Self.step }
            // A folder's row must not move when the folder opens, so its card reaches up into the gap above the row.
            if line.depth == 0, case .folder(_, collapsed: false) = line.kind { card = (line.id, y - Self.cardReach) }
            put(run, depth: line.depth)
        }
        closeCard()
        if input.gap == .pinnedEnd { y += Self.step }
        dividerY = y
        y += input.divider
        for (index, run) in Self.runs(input.open, kinds: nil, splits: input.splits) {
            if input.gap == .open(index) { y += Self.step }
            put(run, depth: 0)
        }
        if input.gap == .open(input.open.count) { y += Self.step }
        newTab = CGRect(x: 8, y: y, width: width - 16, height: Self.rowHeight)
        y += Self.step
        height = y + 4
    }

    // A split's tabs share one row only while they sit together in its order, so a drop slot never falls between them.
    public static func runs(_ ids: [String], kinds: [ShelfLine.Kind]?, splits: [[String]]) -> [(index: Int, ids: [String])] {
        var result: [(index: Int, ids: [String])] = []
        var index = 0
        while index < ids.count {
            let tab = kinds.map { $0[index] == .tab } ?? true
            let run = tab ? splits.first { $0.first == ids[index] } : nil
            if let run, index + run.count <= ids.count, Array(ids[index..<index + run.count]) == run {
                result.append((index, run))
                index += run.count
            } else {
                result.append((index, [ids[index]]))
                index += 1
            }
        }
        return result
    }

    // The rows any part of which falls in the range, in list order.
    public func ids(in range: ClosedRange<CGFloat>) -> [String] {
        var low = 0, high = units.count
        while low < high {
            let mid = (low + high) / 2
            if units[mid].top + Self.rowHeight < range.lowerBound { low = mid + 1 } else { high = mid }
        }
        var result: [String] = []
        var index = low
        while index < units.count, units[index].top <= range.upperBound {
            result += units[index].ids
            index += 1
        }
        return result
    }

    // The first run a point above its bottom edge falls in, given each run's top (which only grows) and how far past its top it counts.
    public static func firstRun(tops: [CGFloat], before y: CGFloat, reach: (Int) -> CGFloat) -> Int? {
        var low = 0, high = tops.count
        while low < high {
            let mid = (low + high) / 2
            if y < tops[mid] + reach(mid) { high = mid } else { low = mid + 1 }
        }
        return low < tops.count ? low : nil
    }

    public static func == (a: ListLayout, b: ListLayout) -> Bool {
        a.rows == b.rows && a.backdrops == b.backdrops && a.cards == b.cards && a.order == b.order
            && a.dividerY == b.dividerY && a.newTab == b.newTab && a.height == b.height
    }
}
