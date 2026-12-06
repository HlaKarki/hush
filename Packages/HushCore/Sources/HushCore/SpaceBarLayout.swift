import CoreGraphics

// Where the Downloads button and each Space button sit in the sidebar's Space bar.
public struct SpaceBarLayout {
    public let downloads: CGRect
    public let frames: [CGRect]

    public init(count: Int, width: CGFloat, height: CGFloat) {
        let full: CGFloat = 26
        downloads = CGRect(x: 8, y: (height - full) / 2, width: full, height: full)
        let spread = CGFloat(count) * full + CGFloat(max(0, count - 1)) * 10
        let clear = downloads.maxX + 10
        // Spaces that clear the button keep the sidebar's middle, so the button changes nothing for a few Spaces.
        let room = (width - spread) / 2 >= clear ? (left: CGFloat(8), right: width - 8) : (left: clear, right: width - 8)
        let space = room.right - room.left
        var size = full
        var gap: CGFloat = 10
        if count > 1, spread > space {
            gap = (space - CGFloat(count) * size) / CGFloat(count - 1)
            if gap < 4 {
                gap = 4
                size = (space - CGFloat(count - 1) * gap) / CGFloat(count)
            }
        }
        let total = CGFloat(count) * size + CGFloat(max(0, count - 1)) * gap
        let left = room.left + (space - total) / 2
        frames = (0..<count).map { CGRect(x: left + CGFloat($0) * (size + gap), y: (height - size) / 2, width: size, height: size) }
    }
}
