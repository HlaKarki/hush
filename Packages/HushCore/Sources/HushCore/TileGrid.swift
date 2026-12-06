import CoreGraphics

// Frames are in sidebar points from the top left, so they match the flipped tab list.
public struct TileGrid: Equatable, Sendable {
    static let tileHeight: CGFloat = 44
    static let perLine = 4
    static let gap: CGFloat = 6
    static let inset: CGFloat = 8
    static let top: CGFloat = 4

    public let count: Int
    public let width: CGFloat

    public init(count: Int, width: CGFloat) {
        self.count = max(count, 0)
        self.width = width
    }

    private var lines: Int { (count + Self.perLine - 1) / Self.perLine }
    private var columns: Int { max(min(count, Self.perLine), 1) }
    private var tileWidth: CGFloat { (width - 2 * Self.inset - Self.gap * CGFloat(columns - 1)) / CGFloat(columns) }

    public var height: CGFloat { count == 0 ? 0 : Self.top + CGFloat(lines) * (Self.tileHeight + Self.gap) }

    public var frames: [CGRect] {
        (0..<count).map { index in
            CGRect(x: Self.inset + CGFloat(index % Self.perLine) * (tileWidth + Self.gap),
                   y: Self.top + CGFloat(index / Self.perLine) * (Self.tileHeight + Self.gap),
                   width: tileWidth, height: Self.tileHeight)
        }
    }

    public func index(at point: CGPoint) -> Int {
        guard count > 0 else { return 0 }
        let column = Int(((point.x - Self.inset + Self.gap / 2) / (tileWidth + Self.gap)).rounded(.down))
        let line = Int(((point.y - Self.top + Self.gap / 2) / (Self.tileHeight + Self.gap)).rounded(.down))
        let index = min(max(line, 0), lines - 1) * Self.perLine + min(max(column, 0), columns - 1)
        return min(index, count - 1)
    }
}
