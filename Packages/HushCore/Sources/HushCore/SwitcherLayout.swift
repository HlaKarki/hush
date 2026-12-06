import CoreGraphics

// Where the Ctrl+Tab strip and its tiles sit: one row of tiles, each a 3:2 thumbnail over a one-line label.
public struct SwitcherLayout: Equatable, Sendable {
    static let fullTile: CGFloat = 164
    static let pad: CGFloat = 10
    static let inset: CGFloat = 12
    static let margin: CGFloat = 16
    static let gap: CGFloat = 8
    static let label: CGFloat = 18

    public let tile: CGSize
    public let thumbnail: CGSize
    // The panel's left edge in the window, and its size.
    public let x: CGFloat
    public let width: CGFloat
    public let height: CGFloat

    // The panel centers on the card and stays inside the window, so a narrow window shrinks the tiles before any leaves it.
    public static func fit(count: Int, cardX: CGFloat, cardWidth: CGFloat, window: CGFloat) -> SwitcherLayout {
        let room = window - margin * 2 - inset * 2
        let tileWidth = min(fullTile, (room / CGFloat(max(count, 1))).rounded(.down))
        let thumbWidth = tileWidth - pad * 2
        let thumbnail = CGSize(width: thumbWidth, height: (thumbWidth * 2 / 3).rounded())
        let tile = CGSize(width: tileWidth, height: pad + thumbnail.height + gap + label + pad)
        let width = tileWidth * CGFloat(count) + inset * 2
        let centered = (cardX + cardWidth / 2 - width / 2).rounded()
        let x = max(margin, min(centered, window - margin - width))
        return SwitcherLayout(tile: tile, thumbnail: thumbnail, x: x, width: width, height: tile.height + inset * 2)
    }

    // Tile frames in the panel, left to right, from its top left.
    public func tileFrames(_ count: Int) -> [CGRect] {
        (0..<count).map { CGRect(x: Self.inset + CGFloat($0) * tile.width, y: Self.inset, width: tile.width, height: tile.height) }
    }

    // The thumbnail and the label under it, in the tile from its top left.
    public var thumbnailFrame: CGRect { CGRect(x: Self.pad, y: Self.pad, width: thumbnail.width, height: thumbnail.height) }
    public var labelFrame: CGRect {
        CGRect(x: Self.pad, y: Self.pad + thumbnail.height + Self.gap, width: thumbnail.width, height: Self.label)
    }
}
